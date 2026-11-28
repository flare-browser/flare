// Real-runtime checks. Uses only generated fixtures, a loopback server and a
// uniquely owned profile; never attaches to an existing browser or Keychain.
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import fs from 'node:fs/promises';
import http from 'node:http';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createHash, randomUUID } from 'node:crypto';
import zlib from 'node:zlib';
import { isDeepStrictEqual } from 'node:util';

const project = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const native = process.argv.includes('--native');
const ubOL = process.argv.includes('--ubol');
const gui = process.argv.includes('--gui');
const layoutOnly = process.argv.includes('--layout-only');
const workspaceOnly = process.argv.includes('--workspace-only');
const closeOnly = process.argv.includes('--close-only');
const autofillOnly = process.argv.includes('--autofill-only');
if (autofillOnly && !native) throw new Error('--autofill-only requires --native');
const clipboardOnly = process.argv.includes('--clipboard-only');
if (clipboardOnly && !native) throw new Error('--clipboard-only requires --native');
const archiveOnly = process.argv.includes('--archive-only');
if (archiveOnly && !native) throw new Error('--archive-only requires --native');
const transferOnly = process.argv.includes('--transfer-only');
const managerOnly = process.argv.includes('--manager-only');
const viewsOnly = process.argv.includes('--views-only');
if (viewsOnly && !native) throw new Error('--views-only requires --native');
if (process.argv.includes('--nested-splits') && (!viewsOnly || !native || !process.argv.includes('--patched-cef'))) throw new Error('--nested-splits requires --native --views-only --patched-cef');
const crossGroupOnly = process.argv.includes('--cross-group-only');
const crossGroupSplits = crossGroupOnly || process.argv.includes('--cross-group-splits');
if (crossGroupSplits && (!native || !viewsOnly || !process.argv.includes('--patched-cef') || !process.argv.includes('--nested-splits'))) throw new Error('--cross-group-splits requires --native --views-only --patched-cef --nested-splits');
if (managerOnly && !native) throw new Error('--manager-only requires --native');
if (transferOnly && !native) throw new Error('--transfer-only requires --native');
if (closeOnly && !native) throw new Error('--close-only requires --native');
if (workspaceOnly && !native) throw new Error('--workspace-only requires --native');
const testLayout = layoutOnly || process.argv.includes('--layout');
const layoutWindows = {a:randomUUID(), b:randomUUID()};
let savedSpace, savedFavorite;
// FLARE_CHROMIUM_BUILD_DIR selects another build, such as one against Flare's patched CEF.
const binary = path.join(process.env.FLARE_CHROMIUM_BUILD_DIR || path.join(project,'build/chromium'), 'Release/FlareChromium.app/Contents/MacOS/FlareChromium');
await fs.access(binary);
const root = await fs.mkdtemp(path.join(os.tmpdir(), 'flare-chromium-smoke-'));
const extension = path.join(root, 'extension');
await fs.mkdir(extension);
let checks = 0;
const failures = [];
const interruption = new AbortController();
const interrupt = () => interruption.abort(new Error('Chromium smoke test interrupted'));
process.once('SIGINT', interrupt);
process.once('SIGTERM', interrupt);
function check(value, message) { assert.ok(value, message); checks++; console.log(`PASS ${message}`); }
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
async function until(fn, label, timeout = 20000) {
  const end = Date.now() + timeout;
  let last;
  while (Date.now() < end) {
    interruption.signal.throwIfAborted();
    try { const value = await fn(); if (value) return value; } catch (error) { last = error; }
    await delay(100);
  }
  throw new Error(`Timed out: ${label}${last ? ': ' + last.message : ''}`);
}
class CDP {
  constructor(socket) {
    this.socket = socket; this.next = 0; this.pending = new Map(); this.dialogEvents = [];
    socket.addEventListener('message', ({data}) => {
      const response = JSON.parse(data);
      if (response.method?.startsWith('Page.javascriptDialog')) {
        this.dialogEvents.push(response);
        if (this.dialogEvents.length>16) this.dialogEvents.shift();
      }
      const request = this.pending.get(response.id);
      if (!request) return;
      this.pending.delete(response.id); clearTimeout(request.timer);
      response.error ? request.reject(new Error(JSON.stringify(response.error))) : request.resolve(response.result);
    });
    socket.addEventListener('close', () => {
      for (const request of this.pending.values()) {
        clearTimeout(request.timer); request.reject(new Error('CDP disconnected'));
      }
      this.pending.clear();
    });
  }
  async send(method, params = {}, sessionId) {
    const id = ++this.next;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => { this.pending.delete(id); reject(new Error(`Timeout: ${method}`)); }, 10000);
      this.pending.set(id, {resolve, reject, timer});
      this.socket.send(JSON.stringify({id, method, params, sessionId}));
    });
  }
  async targets() { return (await this.send('Target.getTargets')).targetInfos; }
  async attach(id) { return (await this.send('Target.attachToTarget', {targetId:id, flatten:true})).sessionId; }
  // An extension worker's target is listed before its script has loaded. An evaluate whose promise rejects in that gap
  // (chrome.* is not there yet) reaches a Chromium CHECK in the worker's rejection handler (worker_global_scope.cc,
  // `url_.IsValid()`): the worker's process aborts, its target goes away and CDP never answers, which the caller sees as
  // `Timeout: Runtime.evaluate`. So attach, then wait with a synchronous probe, which has no promise to reject.
  async attachWorker(id) {
    const sessionId = await this.attach(id);
    await until(async () => (await this.send('Runtime.evaluate', {expression:"typeof chrome?.tabs?.query==='function'", returnByValue:true}, sessionId)).result?.value === true, 'extension worker script');
    return sessionId;
  }
  async evaluate(sessionId, expression) {
    const result = await this.send('Runtime.evaluate', {expression, awaitPromise:true, returnByValue:true, userGesture:true}, sessionId);
    if (result.exceptionDetails) throw new Error(result.exceptionDetails.exception?.description || result.exceptionDetails.text);
    return result.result.value;
  }
  close() { this.socket.close(); }
}
// A small solid PNG for the favicon fixtures.
function pngIcon(r,g,b) {
  const w=16, h=16, stride=w*4+1, raw=Buffer.alloc(stride*h);
  for (let y=0;y<h;y++) for (let x=0;x<w;x++) { const o=y*stride+1+x*4; raw[o]=r; raw[o+1]=g; raw[o+2]=b; raw[o+3]=255; }
  const chunk=(type,data)=>{
    const length=Buffer.alloc(4); length.writeUInt32BE(data.length);
    const body=Buffer.concat([Buffer.from(type),data]), crc=Buffer.alloc(4); crc.writeUInt32BE(zlib.crc32(body)>>>0);
    return Buffer.concat([length,body,crc]);
  };
  const header=Buffer.alloc(13); header.writeUInt32BE(w,0); header.writeUInt32BE(h,4); header[8]=8; header[9]=6;
  return Buffer.concat([Buffer.from([137,80,78,71,13,10,26,10]),chunk('IHDR',header),chunk('IDAT',zlib.deflateSync(raw)),chunk('IEND',Buffer.alloc(0))]);
}
// Decodes an 8-bit RGB or RGBA PNG (all five scanline filters), for checking real captures pixel by pixel.
function decodePNG(buffer) {
  assert.deepEqual([...buffer.subarray(0,8)],[137,80,78,71,13,10,26,10],'a capture is a PNG');
  let offset=8, width=0, height=0, depth=0, type=0; const parts=[];
  while (offset<buffer.length) {
    const length=buffer.readUInt32BE(offset), kind=buffer.toString('latin1',offset+4,offset+8), data=buffer.subarray(offset+8,offset+8+length);
    if (kind==='IHDR') { width=data.readUInt32BE(0); height=data.readUInt32BE(4); depth=data[8]; type=data[9]; }
    if (kind==='IDAT') parts.push(data);
    offset+=12+length;
  }
  assert.ok(depth===8 && (type===2 || type===6),'PNG captures are 8-bit RGB or RGBA');
  const bpp=type===6?4:3, stride=width*bpp, raw=zlib.inflateSync(Buffer.concat(parts)), pixels=Buffer.alloc(stride*height);
  for (let y=0;y<height;y++) {
    const filter=raw[y*(stride+1)], line=raw.subarray(y*(stride+1)+1,(y+1)*(stride+1)), out=pixels.subarray(y*stride,(y+1)*stride), above=y?pixels.subarray((y-1)*stride,y*stride):Buffer.alloc(stride);
    for (let x=0;x<stride;x++) {
      const a=x>=bpp?out[x-bpp]:0, b=above[x], c=x>=bpp?above[x-bpp]:0;
      const p=a+b-c, pa=Math.abs(p-a), pb=Math.abs(p-b), pc=Math.abs(p-c);
      const predictor=[0,a,b,(a+b)>>1,pa<=pb&&pa<=pc?a:pb<=pc?b:c][filter];
      out[x]=(line[x]+predictor)&255;
    }
  }
  return {width,height,pixel:(x,y)=>{const o=y*stride+x*bpp;return [pixels[o],pixels[o+1],pixels[o+2]];}};
}
const faviconHits = {};
let blockedHits = 0;
const slowDownloadHits = {};
let vendorAdHits = 0;
let generateRequests = 0;
const boostHits = [];
const boostCSP = "default-src 'self'; script-src 'none'; frame-src 'self'";
const server = http.createServer((request, response) => {
  // Passwords and autofill. Local pages only; every credential and card here is fake.
  if (request.url.split('?')[0] === '/login-form') {
    response.setHeader('Content-Type','text/html');
    response.end('<!doctype html><title>Login fixture</title><form id="f" method="post" action="/login-done"><input id="u" name="username" autocomplete="username"><input id="p" name="password" type="password" autocomplete="current-password"><button id="go" type="submit">Sign in</button></form>'); return;
  }
  if (request.url === '/login-done') { response.setHeader('Content-Type','text/html'); request.resume(); response.end('<!doctype html><title>Signed in</title><p>fake session</p>'); return; }
  // JavaScript Site Styles. The strict pages forbid every script; /style-open allows them and records what its first
  // inline script could already see; /style-cross frames other origins; /style-hit records the beacons of cross-origin Site Styles.
  if (request.url.startsWith('/style-hit')) { boostHits.push(new URL(request.url,'http://x').searchParams.get('o')); response.statusCode = 204; response.end(); return; }
  if (request.url === '/style-csp' || request.url === '/style-csp-two') {
    response.writeHead(200,{'Content-Type':'text/html','Content-Security-Policy':boostCSP});
    response.end('<!doctype html><title>Site Style CSP</title><p>strict</p><iframe id="same" src="/style-frame"></iframe>'); return;
  }
  if (request.url === '/style-frame') { response.writeHead(200,{'Content-Type':'text/html','Content-Security-Policy':boostCSP}); response.end('<!doctype html><title>Site Style frame</title><p>frame</p>'); return; }
  if (request.url === '/style-open') {
    response.setHeader('Content-Type','text/html');
    response.end('<!doctype html><title>Site Style open</title><script>document.documentElement.setAttribute("data-name-at-first-script",window.name)</script><p>open</p>'); return;
  }
  if (request.url === '/style-leaf') { response.setHeader('Content-Type','text/html'); response.end('<!doctype html><title>Site Style leaf</title><p>leaf</p>'); return; }
  if (request.url.startsWith('/style-cross')) {
    const query = new URL(request.url,'http://x').searchParams;
    response.setHeader('Content-Type','text/html');
    response.end(`<!doctype html><title>Site Style cross</title><iframe src="${query.get('a')}"></iframe><iframe src="${query.get('b')}"></iframe>`); return;
  }
  if (request.url.startsWith('/ads/!rotator/')) {
    vendorAdHits++; response.end('Flare vendor ad fixture'); return;
  }
  if (request.url === '/blocked') { blockedHits++; response.end('should be blocked'); return; }
  if (request.url === '/translate') {
    // Page text for translation: plain paragraphs, text that looks like markup or script, and parts that must stay untouched.
    response.setHeader('Content-Type','text/html');
    response.end('<!doctype html><title>Translate fixture</title><p id="a">Hello world</p><p id="b">Say "hi"; alert(1) \\ \u2028 end</p><p id="c">&lt;img src=x onerror="window.pwned=1"&gt; literal</p><textarea id="t">Do not touch</textarea><pre>code kept</pre><script>window.pwned=0</script>'); return;
  }
  if (request.url === '/find') {
    // Find in page: three matches far apart (so moving between them scrolls), one phrase to select, and no fourth match.
    response.setHeader('Content-Type','text/html');
    response.end('<!doctype html><title>Find fixture</title><style>p{margin:0;height:1800px}</style><p id="one">first needle here</p><p id="two">second Needle here</p><p id="three">third NEEDLE here</p><p id="pick">haystack words</p>'); return;
  }
  if (request.url === '/media') {
    response.setHeader('Content-Type','text/html');
    response.end('<!doctype html><title>Media fixture</title><audio id="a" src="/silence.wav" loop></audio>'); return;
  }
  if (request.url === '/silence.wav') {
    // Eight seconds of silence, so a check never makes a sound.
    const rate=8000, count=rate*8, wav=Buffer.alloc(44+count,128);
    wav.write('RIFF',0); wav.writeUInt32LE(36+count,4); wav.write('WAVEfmt ',8); wav.writeUInt32LE(16,16); wav.writeUInt16LE(1,20); wav.writeUInt16LE(1,22);
    wav.writeUInt32LE(rate,24); wav.writeUInt32LE(rate,28); wav.writeUInt16LE(1,32); wav.writeUInt16LE(8,34); wav.write('data',36); wav.writeUInt32LE(count,40);
    response.writeHead(200,{'Content-Type':'audio/wav','Content-Length':wav.length}); response.end(wav); return;
  }
  if (request.url === '/report') {
    response.setHeader('Content-Type','text/html');
    response.end('<!doctype html><title>Quarterly Report</title><a id="get" href="/download-generic">Get</a>'); return;
  }
  if (request.url === '/api/generate' && request.method === 'POST') {
    // A stand-in for the local model: it reports whether the page text reached it.
    let body = ''; request.on('data', c => body += c);
    request.on('end', () => {
      const prompt = JSON.parse(body).prompt ?? '';
      generateRequests++;
      response.setHeader('Content-Type','application/json');
      response.end(JSON.stringify({response: prompt.includes('cardamom') ? 'Fixture answer: the page mentions cardamom.' : 'Fixture answer: no page text.'}));
    });
    return;
  }
  if (request.url === '/ask') {
    response.setHeader('Content-Type','text/html');
    response.end('<!doctype html><title>Recipe notes</title><p>The secret ingredient is cardamom.</p><a id="loop" href="/elsewhere">Elsewhere</a>'); return;
  }
  if (request.url === '/peek-links') {
    // localhost and 127.0.0.1 are different sites to Peek's rule; /same stays on this one.
    const port = server.address().port;
    response.setHeader('Content-Type','text/html');
    response.end(`<!doctype html><title>Peek links</title><a id="away" href="http://localhost:${port}/away" style="display:block;padding:20px">Away</a><a id="same" href="/same" style="display:block;padding:20px">Same</a>`); return;
  }
  if (request.url === '/fav-icon.png' || request.url === '/favicon.ico') {
    faviconHits[request.url] = (faviconHits[request.url] ?? 0) + 1;
    response.writeHead(200, {'Content-Type':'image/png'});
    response.end(request.url === '/favicon.ico' ? pngIcon(0,200,0) : pngIcon(220,0,0)); return;
  }
  if (request.url === '/fav-regular' || request.url === '/fav-private') {
    response.setHeader('Content-Type','text/html');
    response.end('<!doctype html><title>Icon page</title><link rel="icon" href="/fav-icon.png"><p>icon</p>'); return;
  }
  if (request.url === '/frames') {
    const port = server.address().port;
    response.setHeader('Content-Type','text/html');
    response.end(`<!doctype html><title>Frames</title><script>addEventListener('message',e=>{for(const f of document.querySelectorAll('iframe'))if(f.contentWindow===e.source)document.documentElement.setAttribute('data-'+f.id,e.data.color)})</script><iframe id="same" src="/frame"></iframe><iframe id="cross" src="http://localhost:${port}/frame"></iframe>`); return;
  }
  if (request.url === '/frame') {
    response.setHeader('Content-Type','text/html');
    response.end('<!doctype html><title>Frame</title><p>frame</p><script>setInterval(()=>parent.postMessage({color:getComputedStyle(document.documentElement).outlineColor},"*"),100)</script>'); return;
  }
  if (request.url === '/pick') {
    // The page tries to see the picker: own-property traps on the target, and listeners for the picking click.
    response.setHeader('Content-Type','text/html');
    response.end('<!doctype html><title>Pick</title><div class="card"><p id="victim" class="x">two</p><p class="x">three</p></div><script>const t=document.getElementById("victim");for(const name of ["localName","id","classList","parentElement"])Object.defineProperty(t,name,{get(){window.__trap=true;return undefined}});for(const type of ["click","mousedown","mouseup","pointerdown"])document.addEventListener(type,()=>{window.__pageClicked=true})</script>'); return;
  }
  if (request.url === '/download-generic') {
    response.writeHead(200, {'Content-Type':'application/pdf','Content-Disposition':'attachment; filename="download.pdf"'});
    response.end('%PDF-1.4 Flare fixture'); return;
  }
  if (request.url === '/capture' || request.url === '/capture-tall') {
    // Three bands of known colour: red 0-600, green 600-2200, blue 2200 to the end. The tall page is 12000 px high.
    const total = request.url === '/capture' ? 3000 : 12000;
    response.setHeader('Content-Type','text/html');
    response.end(`<!doctype html><title>Capture fixture</title><meta name="viewport" content="width=device-width, initial-scale=1"><style>html,body{margin:0}div{width:100%}#a{height:600px;background:rgb(255,0,0)}#b{height:1600px;background:rgb(0,255,0)}#c{height:${total-2200}px;background:rgb(0,0,255)}</style><div id="a"></div><div id="b"></div><div id="c"></div>`); return;
  }
  // Downloads. A page of links, a small file, and a file served slowly enough to pause, resume, cancel and retry.
  if (request.url === '/downloads') {
    response.setHeader('Content-Type','text/html');
    response.end('<!doctype html><title>Downloads</title><a id="small" href="/dl-small" style="display:block;padding:12px">small</a><a id="slow" href="/dl-slow?n=a" style="display:block;padding:12px">slow</a><a id="slow2" href="/dl-slow?n=b" style="display:block;padding:12px">slow2</a><a id="slow3" href="/dl-slow?n=c" style="display:block;padding:12px">slow3</a>'); return;
  }
  if (request.url === '/dl-small') {
    response.writeHead(200, {'Content-Type':'application/octet-stream','Content-Disposition':'attachment; filename="flare-small.txt"'});
    response.end('Flare small download'); return;
  }
  if (request.url.startsWith('/dl-slow')) {
    const name = new URL(request.url,'http://x').searchParams.get('n') ?? 'a';
    slowDownloadHits[name] = (slowDownloadHits[name] ?? 0) + 1;
    const chunk = Buffer.alloc(256*1024, 0x61), chunks = 24;
    response.writeHead(200, {'Content-Type':'application/octet-stream','Content-Length':String(chunk.length*chunks),'Content-Disposition':`attachment; filename="flare-slow-${name}.bin"`});
    let sent = 0;
    const timer = setInterval(()=>{
      if (response.destroyed) { clearInterval(timer); return; }
      if (sent >= chunks) { clearInterval(timer); response.end(); return; }
      response.write(chunk); sent++;
    }, 150);
    response.on('close',()=>clearInterval(timer));
    return;
  }
  if (request.url === '/download') {
    response.writeHead(200, {'Content-Type':'application/octet-stream','Content-Disposition':'attachment; filename="flare-fixture.txt"'});
    response.end('Flare download fixture'); return;
  }
  response.setHeader('Content-Type', 'text/html');
  response.end('<!doctype html><title>Flare fixture</title><input id="edit"><p>Local fixture</p>');
});
await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
const origin = `http://127.0.0.1:${server.address().port}`;
await fs.writeFile(path.join(extension, 'manifest.json'), JSON.stringify({
  manifest_version:3, name:'Flare Smoke', version:'1.0.0',
  permissions:['storage','tabs','downloads','declarativeNetRequest'], host_permissions:[`${origin}/*`],
  background:{service_worker:'worker.js'}, action:{default_popup:'popup.html'},
  commands:{_execute_action:{}, 'flare-toggle':{description:'Flare toggle command'}},
  content_scripts:[{matches:[`${origin}/*`], js:['content.js']}],
  declarative_net_request:{rule_resources:[{id:'block',enabled:true,path:'rules.json'}]}
}));
await fs.writeFile(path.join(extension, 'worker.js'), `
chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (message === 'hello') { reply({ok:true,tab:sender.tab?.id}); }
});
// Every onCommand call is kept in session storage, so a worker that sleeps and wakes loses nothing.
chrome.commands.onCommand.addListener(async (command, tab) => {
  const {calls = []} = await chrome.storage.session.get('calls');
  calls.push({command, tabId:tab?.id ?? null, tabUrl:tab?.url ?? null});
  await chrome.storage.session.set({calls});
});
self.snapshot = async () => ({tabs:await chrome.tabs.query({}),storage:await chrome.storage.local.get(null)});
`);
await fs.writeFile(path.join(extension, 'content.js'), `chrome.runtime.sendMessage('hello').then(r=>document.documentElement.dataset.flareExtension=String(r.ok&&r.tab>0));`);
await fs.writeFile(path.join(extension, 'popup.html'), '<!doctype html><title>Flare action popup</title><script src="popup.js"></script>');
await fs.writeFile(path.join(extension, 'popup.js'), `chrome.runtime.sendMessage('hello').then(r=>{document.title=r.ok?'Flare popup verified':'failed';});`);
await fs.writeFile(path.join(extension, 'rules.json'), JSON.stringify([
  {id:1,priority:1,action:{type:'block'},condition:{urlFilter:`${origin}/blocked`,resourceTypes:['xmlhttprequest']}}
]));


// Chrome's own password manager and autofill. Flare's part is the menu entries, the switches (Chrome
// preferences of the window's profile) and the private-window rule. Saving a login needs a click on Chrome's save bubble, which
// is native window UI that no hook here can see or press, so logins, addresses and cards are stored through the managers' own
// APIs and everything after (listing, filling, the switches, profile and private separation) is read back from Chrome.
// Everything stays fake and local: a mock keychain, fixture pages from this server, no network and no clipboard.
async function autofillCase(app, {profiles = true} = {}) {
  const state = async command => { app.child.stdin.write(command+'\n'); return until(()=>app.layoutReports.shift(),command); };
  const switchOf = (reply, id) => reply.autofill.switches.find(x=>x.id===id);
  const shellOf = pick => until(async()=>(await nativeCommand(app,'status')).find(pick),'native window');
  const contexts = async () => new Set((await app.cdp.targets()).filter(t=>t.type==='page').map(t=>t.browserContextId));
  const pageIn = (url, context) => until(async()=>(await app.cdp.targets()).find(t=>t.type==='page' && t.url.startsWith(url) && (!context || t.browserContextId===context)), url+' page');
  const rpc = (session, expression) => app.cdp.evaluate(session, expression);
  const opened = async (id, url, context) => { const reply = await state('autofill open '+id); return {reply, target: reply.ok ? await pageIn(url, context).catch(()=>null) : null}; };
  const attach = async target => app.cdp.attach(target.targetId);
  const logins = session => rpc(session, `new Promise(r=>chrome.passwordsPrivate.getSavedPasswordList(l=>r(l.map(e=>e.username))))`);
  const addresses = session => rpc(session, `new Promise(r=>chrome.autofillPrivate.getAddressList(l=>r(l.length)))`);
  const cards = session => rpc(session, `new Promise(r=>chrome.autofillPrivate.getCreditCardList(l=>r(l.length)))`);
  let loads = 0;
  const filled = async session => {
    await app.cdp.send('Page.navigate',{url:`${origin}/login-form?n=${++loads}`},session);
    await until(()=>rpc(session,`document.readyState==='complete'&&!!document.getElementById('u')`),'login page');
    return until(async()=>(await rpc(session,`document.getElementById('u').value`))||null,'filled',5000).catch(()=>'');
  };
  check(app.mockKeychain, 'the test launch passed --use-mock-keychain, so no password or card reaches the login Keychain');

  const first = await shellOf(x=>x.profile===null && !x.private);
  await nativeCommand(app,'focus '+first.selected);
  const defaultContext = app.context;
  const initial = await state('autofill state');
  check(initial.autofill.switches.length===3 && initial.autofill.switches.every(x=>x.has && x.can), 'the three Chrome preferences exist and CEF lets Flare set them for the profile');
  check(initial.autofill.switches.every(x=>x.on===true) && initial.autofill.editable===true && initial.autofill.private===false, 'all three switches start on in a normal window');

  // The managers load in a tab of this profile, and their Chrome APIs answer.
  const passwords = await opened('passwords','chrome://password-manager',defaultContext);
  check(!!passwords.target, 'Passwords… opens chrome://password-manager in a tab of the current profile');
  const passwordsSession = await attach(passwords.target);
  check(await rpc(passwordsSession,`typeof chrome.passwordsPrivate`)==='object', 'the Password Manager page has Chrome\'s own password API');
  const payments = await opened('payments','chrome://settings/payments',defaultContext);
  check(!!payments.target, 'Payment Methods… opens chrome://settings/payments in a tab of the current profile');
  const addressesPage = await opened('addresses','chrome://settings/autofill',defaultContext);
  check(!!addressesPage.target, 'Addresses… lands on chrome://settings/autofill, where Chrome lists and edits addresses');
  const settingsSession = await attach(addressesPage.target);
  check(await rpc(settingsSession,`typeof chrome.autofillPrivate`)==='object', 'the settings page has Chrome\'s own autofill API');

  // Entries stored through the managers (the save bubble itself cannot be pressed here).
  check(await rpc(passwordsSession,`new Promise(r=>chrome.passwordsPrivate.addPassword({url:${JSON.stringify(origin+'/')},username:'flare-user',password:'flare-fake-pass-1',note:'',useAccountStore:false},()=>r('ok')))`)==='ok','a fake login is stored through Chrome\'s Password Manager');
  check(await until(async()=>(await logins(passwordsSession)).includes('flare-user'),'saved login listed'), 'the Password Manager lists the saved login');
  await rpc(settingsSession,`chrome.autofillPrivate.saveAddress({fields:[{type:'NAME_FULL',value:'Flare Fixture'},{type:'ADDRESS_HOME_LINE1',value:'1 Fake Way'},{type:'ADDRESS_HOME_CITY',value:'Faketown'},{type:'ADDRESS_HOME_STATE',value:'CA'},{type:'ADDRESS_HOME_ZIP',value:'94000'},{type:'ADDRESS_HOME_COUNTRY',value:'US'}]});true`);
  await rpc(settingsSession,`chrome.autofillPrivate.saveCreditCard({name:'Flare Fixture',cardNumber:'4111111111111111',expirationMonth:'12',expirationYear:'2035'});true`);
  check(await until(async()=>(await addresses(settingsSession))===1,'saved address'), 'a fake address is stored through Chrome\'s autofill settings');
  check(await until(async()=>(await cards(settingsSession))===1,'saved card'), 'a fake card number is stored (local card, mock keychain) through Chrome\'s autofill settings');

  // Offered back: Chrome fills the saved username when the login page loads.
  const created = await app.cdp.send('Target.createTarget',{url:'about:blank'});
  const fillSession = await app.cdp.attach(created.targetId);
  check(await filled(fillSession)==='flare-user', 'Chrome fills the saved username on the site\'s login page');
  // The switch is Chrome's "offer to save" preference: it reads back, and it does not take away what is already saved.
  await state('autofill set passwords false');
  check(switchOf(await state('autofill state'),'passwords').on===false, 'the Offer to Save Passwords switch writes the preference and reads it back');
  check(await filled(fillSession)==='flare-user', 'with the switch off, saved logins are still filled (it controls offers to save, as in Chrome)');
  await state('autofill set passwords true');
  await state('autofill set addresses false'); await state('autofill set payments false');
  const off = await state('autofill state');
  check(off.autofill.switches.filter(x=>x.id!=='passwords').every(x=>x.on===false) && switchOf(off,'passwords').on===true, 'the address and payment switches write their own preferences');
  await state('autofill set addresses true'); await state('autofill set payments true');

  // A second profile has its own preferences and its own saved data. (In the Views host the profile window is made once the
  // profile's request context reports it is initialized; it once aborted in CEF, "Uninitialized context".)
  if (profiles) {
  const before = await contexts();
  const work = (await layoutCommand(app,'createProfile',first.layoutWindow,{name:'Autofill'})).id;
  const home = (await layoutCommand(app,'snapshot',first.layoutWindow)).layout.selectedWorkspaceID;
  const space = (await layoutCommand(app,'createWorkspace',first.layoutWindow,{name:'Autofill space'})).id;
  await layoutCommand(app,'selectWorkspace',first.layoutWindow,{id:home});
  await layoutCommand(app,'assignProfile',first.layoutWindow,{id:space,profile:work});
  await nativeCommand(app,'ui '+JSON.stringify({operation:'selectWorkspace',workspace:space}));
  const other = await shellOf(x=>x.profile===work && !x.private);
  await nativeCommand(app,'focus '+other.selected);
  const otherPage = await until(async()=>(await app.cdp.targets()).find(t=>t.type==='page' && !before.has(t.browserContextId)),'second profile page');
  const otherContext = otherPage.browserContextId;
  const otherManager = await opened('passwords','chrome://password-manager',otherContext);
  check(!!otherManager.target, 'Passwords… in a second profile opens that profile\'s own manager');
  const otherSession = await attach(otherManager.target);
  check(!(await logins(otherSession)).includes('flare-user'), 'the second profile does not see the first profile\'s saved login');
  const otherSettings = await opened('addresses','chrome://settings/autofill',otherContext);
  const otherSettingsSession = await attach(otherSettings.target);
  check(await addresses(otherSettingsSession)===0 && await cards(otherSettingsSession)===0, 'the second profile does not see the first profile\'s address or card');
  check(await filled(await attach(otherPage))==='', 'the second profile\'s login page is not filled with the first profile\'s login');
  await state('autofill set passwords false');
  const otherOff = switchOf(await state('autofill state'),'passwords').on;
  await nativeCommand(app,'focus '+first.selected);
  check(otherOff===false && switchOf(await state('autofill state'),'passwords').on===true, 'a switch changes only its own profile\'s preference');
  await nativeCommand(app,'focus '+other.selected);
  await state('autofill set passwords true');
  await nativeCommand(app,'focus '+first.selected);
  }

  // Private windows: switches are read-only, nothing saved is filled, and Chrome's managers open in the profile's own window.
  const known = await contexts();
  await nativeCommand(app,'ui '+JSON.stringify({operation:'command',command:'IDC_NEW_INCOGNITO_WINDOW'}));
  const privateTarget = await until(async()=>(await app.cdp.targets()).find(t=>t.type==='page' && !known.has(t.browserContextId)),'private window');
  const priv = await shellOf(x=>x.private);
  await nativeCommand(app,'focus '+priv.selected);
  const privateState = await state('autofill state');
  check(privateState.autofill.private===true && privateState.autofill.editable===false, 'a private window reports itself private, with read-only switches');
  const refused = await state('autofill set passwords false');
  check(refused.ok===false && switchOf(await state('autofill state'),'passwords').on===switchOf(privateState,'passwords').on, 'a private window cannot change a switch');
  check(await filled(await attach(privateTarget))==='', 'a private window is not offered the profile\'s saved login');
  await app.cdp.send('Page.navigate',{url:'chrome://version/'},passwordsSession);
  await until(async()=>(await app.cdp.targets()).find(t=>t.targetId===passwords.target.targetId && t.url.startsWith('chrome://version')),'password tab moved away');
  const privatePasswords = await state('autofill open passwords');
  const reopened = await pageIn('chrome://password-manager',defaultContext).catch(()=>null);
  check(privatePasswords.ok && !!reopened && !(await app.cdp.targets()).some(t=>t.url.startsWith('chrome://password-manager') && t.browserContextId===privateTarget.browserContextId),
    'Passwords… from a private window opens the profile\'s manager in a normal window, never inside the private session');
  await app.cdp.send('Page.navigate',{url:'chrome://settings/payments'},settingsSession);
  await until(async()=>(await app.cdp.targets()).find(t=>t.targetId===addressesPage.target.targetId && t.url.startsWith('chrome://settings/payments')),'settings moved away');
  const privateAddresses = await state('autofill open addresses');
  check(privateAddresses.ok && !!(await pageIn('chrome://settings/autofill',defaultContext).catch(()=>null)), 'Addresses… from a private window lands on the profile\'s autofill settings');
  await app.cdp.send('Target.closeTarget',{targetId:privateTarget.targetId}).catch(()=>{});
  await until(async()=>(await nativeCommand(app,'status')).every(x=>!x.private),'private window released');
  const left = await shellOf(x=>x.profile===null && !x.private);
  await nativeCommand(app,'focus '+left.selected);
  await app.cdp.send('Target.closeTarget',{targetId:created.targetId}).catch(()=>{});
}

// Extension commands. The engine's three exports (list, set, run) are driven through the test controls
// "ext-commands ..." (the same functions the app calls), the shortcuts window's rows through "shortcuts-ext ...", which
// records a keystroke as the window's recorder would without pressing a key, and the command bar through "command-bar".
// Nothing here presses a real key: the last step sends one through DevTools, which is not a person at a keyboard.
async function extensionCommandsCase() {
  const profile = path.join(root,'ext-commands-profile');
  let app = await start(profile,true);
  const reply = async command => { app.child.stdin.write(command+'\n'); return until(()=>app.layoutReports.shift(),command); };
  const list = async () => { const r = await reply('ext-commands list'); return r.ok ? JSON.parse(r.result).filter(c=>c.id===app.fixtureID) : null; };
  const named = (rows, name) => rows?.find(c=>c.command===name);
  const engine = async (op, command, stroke) => (await reply(`ext-commands ${op} ${app.fixtureID} ${command}${stroke===undefined?'':' '+stroke}`));
  const calls = async session => app.cdp.evaluate(session,`chrome.storage.session.get('calls').then(v=>v.calls??[])`);
  const workerSession = async () => {
    const worker = await until(async()=>(await app.cdp.targets()).find(t=>t.type==='service_worker'&&t.url===`chrome-extension://${app.fixtureID}/worker.js`),'extension worker');
    return app.cdp.attachWorker(worker.targetId);
  };
  let rows = await until(async()=>{const r=await list();return r?.length>=2 ? r : null;},'extension commands listed');
  const action = named(rows,'_execute_action'), toggle = named(rows,'flare-toggle');
  check(rows.length===2 && !!action && !!toggle, 'the engine lists the action command and the named manifest command of the extension');
  check(action.extName==='Flare Smoke' && action.description==='' && action.shortcut==='' && action.active===false && action.global===false,
    'the action command has an empty description, no shortcut and is not global');
  check(toggle.description==='Flare toggle command' && toggle.shortcut==='' && toggle.active===false && toggle.global===false,
    'the named command carries its manifest description and starts unbound');
  // Setting.
  const stroke = 'Command+Shift+U';
  check((await engine('set','flare-toggle',stroke)).result==='1','the engine binds a keystroke to the named command');
  rows = await list();
  console.log(`INFO Chrome writes the shortcut as ${JSON.stringify(named(rows,'flare-toggle').shortcut)} after it was set as ${JSON.stringify(stroke)}`);
  check(named(rows,'flare-toggle').shortcut===stroke && named(rows,'flare-toggle').active===true,'the next list shows the new shortcut, Command spelled "Command", with no relaunch');
  check((await engine('set','_execute_action',stroke)).result==='0' && named(await list(),'_execute_action').shortcut==='' && named(await list(),'flare-toggle').shortcut===stroke,
    'a keystroke already bound to another extension command is refused and nothing changes');
  check((await engine('set','flare-toggle','F5')).result==='0' && (await engine('set','flare-toggle','Command+')).result==='0' && (await engine('set','no-such-command','Command+Shift+J')).result==='0',
    'an unparsable keystroke and an unknown command are refused');
  check((await reply(`ext-commands set ${'p'.repeat(32)} flare-toggle Command+Shift+J`)).result==='0', 'an unknown extension is refused');
  // Running.
  const session = await workerSession();
  check((await engine('run','_execute_action')).result==='0' && (await engine('run','flare-toggle')).result==='1', 'running the named command is dispatched; an action command is left to the action run');
  const first = await until(async()=>{const c=await calls(session);return c.length>=1 ? c : null;},'onCommand reaches the worker');
  check(first.length===1 && first[0].command==='flare-toggle' && Number.isInteger(first[0].tabId),`the extension's onCommand receives the command name and the active tab (tab ${first[0].tabId}, url ${JSON.stringify(first[0].tabUrl)})`);
  // The command bar.
  let mark = app.text.length;
  await nativeCommand(app,'command-bar 0 extension');
  const listed = /command bar results: ([^\n]*)/.exec(app.text.slice(mark))?.[1] ?? '';
  check(listed.split(' | ').includes('Flare toggle command') && listed.split(' | ').includes('Open Flare Smoke'),`the command bar lists the named command by its description and the action as "Open <name>" (${listed})`);
  check(/command bar shortcuts: [^\n]*Flare toggle command = ⇧⌘U/.test(app.text.slice(mark)),'the command bar shows the command\'s current shortcut');
  await nativeCommand(app,'command-bar 1 Flare toggle command');
  check((await until(async()=>{const c=await calls(session);return c.length>=2 ? c : null;},'command bar runs the command')).at(-1).command==='flare-toggle','choosing the command in the command bar runs it by name in the extension');
  // The shortcuts window.
  const state = async (command='shortcuts-ext state') => { const r = await reply(command); return r.ok ? r.shortcuts.extensions : null; };
  await reply('show-shortcuts');
  let shown = await until(async()=>{const r=await state();return r?.length>=2 ? r : null;},'shortcuts window extension rows');
  const row = name => shown.find(r=>r.key===`${app.fixtureID}:${name}`);
  check(row('flare-toggle').title==='Flare toggle command' && row('flare-toggle').display==='⇧⌘U' && row('_execute_action').title==='Open Flare Smoke' && row('_execute_action').display==='',
    'the shortcuts window lists the extension\'s commands by name with their shortcuts');
  const record = async (key, keystroke) => (await state(`shortcuts-ext record ${JSON.stringify({key:`${app.fixtureID}:${key}`,keystroke})}`));
  shown = await record('_execute_action','Command+T');
  check(row('_execute_action').problem.includes('Flare already uses') && named(await list(),'_execute_action').shortcut==='','a keystroke Flare uses itself is refused in the row, before the engine is asked');
  shown = await record('_execute_action',stroke);
  check(row('_execute_action').problem.includes('Another extension command') && named(await list(),'_execute_action').shortcut==='','another extension command\'s keystroke is refused in the row');
  shown = await record('_execute_action','Shift+Y');
  check(row('_execute_action').problem.includes('Include') ,'a keystroke without ⌘, ⌃ or ⌥ is refused in the row');
  shown = await record('_execute_action','Command+Shift+Y');
  check(row('_execute_action').problem==='' && row('_execute_action').display==='⇧⌘Y' && named(await list(),'_execute_action').shortcut==='Command+Shift+Y','a recorded keystroke is bound through the window and shown at once');
  shown = await state(`shortcuts-ext clear ${app.fixtureID}:_execute_action`);
  check(row('_execute_action').display==='' && named(await list(),'_execute_action').shortcut==='','the clear button removes the shortcut');
  await reply('close-shortcuts');
  // Clearing and persistence.
  check((await engine('set','flare-toggle','')).result==='1' && named(await list(),'flare-toggle').shortcut==='' && named(await list(),'flare-toggle').active===false,'an empty keystroke clears the binding');
  check((await engine('set','flare-toggle',stroke)).result==='1','the binding is set again for the relaunch');
  // The honest attempt at the real thing: the key combination sent to the page through DevTools.
  const modifiers = 4 | 8;  // Meta, Shift
  const press = async (key, code, windowsVirtualKeyCode) => { for (const type of ['rawKeyDown','keyUp']) await app.cdp.send('Input.dispatchKeyEvent',{type,modifiers,key,code,windowsVirtualKeyCode},app.page); await new Promise(r=>setTimeout(r,2000)); };
  const before = (await calls(session)).length;
  await press('J','KeyJ',74);  // a combination nothing is bound to: the control for the next one
  const control = (await calls(session)).length;
  await press('U','KeyU',85);
  const afterCalls = await calls(session), after = afterCalls.length;
  if (control===before && after===before+1 && afterCalls.at(-1).command==='flare-toggle') check(true,'a key combination sent to the page through DevTools reaches the extension\'s onCommand (an unbound one does not)');
  else console.log('INFO open gap: Command+Shift+U sent to the page through Input.dispatchKeyEvent did not reach the extension (onCommand calls '+before+' -> '+after+'); a real key press in a real window must be checked by a person');
  await stop(app);
  app = await start(profile,true);
  rows = await until(async()=>{const r=await list();return r?.length>=2 ? r : null;},'commands after relaunch');
  check(named(rows,'flare-toggle').shortcut===stroke && named(rows,'_execute_action').shortcut==='','a shortcut set through the engine survives a relaunch of the same profile');
  await engine('set','flare-toggle','');
  await stop(app);
}

let running;
const logs = [];
async function start(profile, loadExtension = true, restore = false, anyPage = false) {
  const reserve = net.createServer();
  await new Promise(resolve => reserve.listen(0, '127.0.0.1', resolve));
  const port = reserve.address().port;
  await new Promise(resolve => reserve.close(resolve));
  const child = spawn(binary, [`--flare-data-root=${profile}`,...(restore ? [] : [`--flare-url=${origin}/`]),
    `--remote-debugging-port=${port}`, '--use-mock-keychain','--flare-test-notifications','--no-first-run',
        ...(loadExtension || (ubOL && !managerOnly) ? ['--enable-unsafe-extension-debugging'] : []),'--flare-test-controls','--use-fake-device-for-media-stream', `--flare-test-download-dir=${profile}-downloads`, ...(native ? ['--flare-native-sidebar'] : []), ...(process.argv.includes('--nested-splits') ? ['--flare-nested-split-prototype'] : []), ...((viewsOnly || process.argv.includes('--store-install')) ? ['--flare-tabbed-views'] : ['--flare-no-tabbed-views'])], {stdio:['pipe','pipe','pipe'],env:{...process.env,FLARE_LIVE_FIXTURE_ORIGIN:origin}});
  // Passwords and cards are only ever stored through Chromium's mock keychain in tests, never the login Keychain.
  assert.ok(child.spawnargs.includes('--use-mock-keychain'), 'every test launch uses the mock keychain');
  assert.ok(child.spawnargs.includes('--flare-test-notifications'), 'every test launch records notifications instead of posting them to the system');
  // Downloads of a test process must never reach the real Downloads folder: the switch is authoritative and points at a temp folder.
  const testDownloadDir = child.spawnargs.find(a=>a.startsWith('--flare-test-download-dir='))?.slice('--flare-test-download-dir='.length);
  assert.ok(testDownloadDir && path.isAbsolute(testDownloadDir) && testDownloadDir.startsWith(path.resolve(profile)) , 'every test launch passes --flare-test-download-dir pointing at a temp folder beside its data root');
  const state = {mockKeychain:true, child, exit:once(child,'exit'), text:'', cdp:null, reports:[], layoutReports:[], menuReports:[], boostReports:[], partial:''};
  running = state;
  child.stdout.on('data', chunk => {
    state.text += chunk; state.partial += chunk;
    const lines = state.partial.split('\n'); state.partial = lines.pop();
    for (const line of lines) {
      if (line.startsWith('FLARE_NATIVE ')) state.reports.push(JSON.parse(line.slice(line.indexOf(' ') + 1)));
      if (line.startsWith('FLARE_LAYOUT ')) state.layoutReports.push(JSON.parse(line.slice(line.indexOf(' ') + 1)));
      if (line.startsWith('FLARE_MENU ')) state.menuReports.push(JSON.parse(line.slice(line.indexOf(' ') + 1)));
      if (line.startsWith('FLARE_BOOST ')) state.boostReports.push(JSON.parse(line.slice(line.indexOf(' ') + 1)));
    }
  });
  child.stderr.on('data', chunk => { state.text += chunk; });
  const info = await until(async () => {
    if (child.exitCode !== null) throw new Error(`Runtime exited: ${child.exitCode}`);
    return (await fetch(`http://127.0.0.1:${port}/json/version`)).json();
  }, 'Chromium debugger startup');
  const socket = new WebSocket(info.webSocketDebuggerUrl);
  await Promise.race([once(socket,'open'), once(socket,'error').then(() => {throw new Error('WebSocket failed');})]);
  state.cdp = new CDP(socket);
  const target = await until(async () => (await state.cdp.targets()).find(t => t.type==='page' && (anyPage || t.url.startsWith(origin))), anyPage ? 'restored page' : 'fixture page');
  state.page = await state.cdp.attach(target.targetId);
  state.pageTarget = target.targetId;
  state.context = target.browserContextId;
  if (loadExtension) {
    state.fixtureID = (await state.cdp.send('Extensions.loadUnpacked', {path:extension})).id;
    await state.cdp.send('Page.reload', {}, state.page);
  }
  return state;
}
async function nativeCommand(app, command) {
  app.child.stdin.write(command+'\n');
  return until(()=>app.reports.shift(), 'native control '+command);
}
async function layoutCommand(app, operation, window, fields = {}) {
  app.child.stdin.write('layout '+JSON.stringify({operation,window,...fields})+'\n');
  const reply = await until(()=>app.layoutReports.shift(), 'layout '+operation);
  assert.ok(reply.ok,JSON.stringify(reply.error));
  return reply;
}
async function initialLayoutCase(app) {
  const home = (await layoutCommand(app,'openWindow',layoutWindows.a)).layout.selectedWorkspaceID;
  await layoutCommand(app,'openWindow',layoutWindows.b);
  savedSpace = (await layoutCommand(app,'createWorkspace',layoutWindows.a,{name:'Projects'})).id;
  const other = (await layoutCommand(app,'snapshot',layoutWindows.b)).layout;
  check(other.workspaces.length===2 && other.selectedWorkspaceID===home,
    'Chromium adapter shares Spaces while preserving another window selection');
  savedFavorite = (await layoutCommand(app,'createTab',layoutWindows.a,{url:origin+'/saved',title:'Saved fixture'})).id;
  await layoutCommand(app,'favorite',layoutWindows.a,{id:savedFavorite,url:origin+'/saved'});
  const a = (await layoutCommand(app,'snapshot',layoutWindows.a)).layout;
  const b = (await layoutCommand(app,'snapshot',layoutWindows.b)).layout;
  check(a.workspaces.find(w=>w.id===savedSpace).favorites[0].id===savedFavorite &&
    !(b.workspaces.find(w=>w.id===home).favorites?.length),
    'Chromium adapter retains workspace-specific saved-site ownership');
  check((await app.cdp.targets()).filter(t=>t.type==='page').length===1,
    'stored layout records do not fabricate duplicate live Chromium pages');
}
async function restoredLayoutCase(app) {
  const a = (await layoutCommand(app,'openWindow',layoutWindows.a)).layout;
  const b = (await layoutCommand(app,'openWindow',layoutWindows.b)).layout;
  check(a.selectedWorkspaceID===savedSpace && a.workspaces.find(w=>w.id===savedSpace).favorites[0].id===savedFavorite,
    'shared Spaces and stable saved-page identity survive Chromium restart');
  check(b.selectedWorkspaceID!==savedSpace && b.workspaces.length===2,
    'independent window selection survives Chromium restart');
}
async function verticalTabCase(app, workerSession, tabs, beforeWidth) {
  const cdp = app.cdp;
  await cdp.evaluate(app.page,'window.flareSplitProof=42');
  await nativeCommand(app,'vertical');
  check(await until(()=>cdp.evaluate(app.page,`innerWidth<${beforeWidth}*0.90&&window.flareSplitProof===42`),'native vertical tab strip viewport'),
    'Chrome vertical tabs resize the live viewport without replacing the page');
  const verticalWidth = await cdp.evaluate(app.page,'innerWidth');
  const verticalSplit = await cdp.evaluate(workerSession,`chrome.tabs.createSplit([${tabs[0].id},${tabs[1].id}])`);
  check(await until(()=>cdp.evaluate(app.page,`innerWidth<${verticalWidth}*0.65&&window.flareSplitProof===42`),'vertical tabs with live split'),
    'vertical tabs and native split share the actual page viewport');
  await cdp.evaluate(workerSession,`chrome.tabs.unsplit(${verticalSplit})`);
  check(await until(()=>cdp.evaluate(app.page,`innerWidth>=${verticalWidth}*0.95&&window.flareSplitProof===42`),'vertical tabs after unsplit'),
    'unsplitting under vertical tabs restores the same live page');
  await cdp.evaluate(workerSession,`chrome.windows.update(${tabs[0].windowId},{focused:true})`);
  check(await cdp.evaluate(workerSession,`chrome.action.openPopup({windowId:${tabs[0].windowId}}).then(()=>true)`),
    'extension action popup opens while vertical tabs are enabled');
  const verticalPopup = await until(async()=>(await cdp.targets()).find(t=>t.url===`chrome-extension://${app.fixtureID}/popup.html`),'vertical-tabs popup');
  const verticalPopupSession = await cdp.attach(verticalPopup.targetId);
  check(await until(()=>cdp.evaluate(verticalPopupSession,`document.title==='Flare popup verified'`),'vertical-tabs popup messaging'),
    'vertical-tab extension popup talks to its background worker');
  await cdp.evaluate(verticalPopupSession,'window.close()');
  await nativeCommand(app,'vertical');
  check(await until(()=>cdp.evaluate(app.page,`innerWidth>=${beforeWidth}*0.95&&window.flareSplitProof===42`),'horizontal tab strip restore'),
    'returning to horizontal tabs preserves the same page and viewport');
}
async function vendorAdBlockCase(app) {
  const lock = JSON.parse(await fs.readFile(path.join(project,'engine/extension-fixtures.lock.json'),'utf8')).extensions.find(e=>e.id==='ubol');
  const directory = path.join(project,'build/dependencies/extensions',lock.id+'-'+lock.version);
  const manifest = JSON.parse(await fs.readFile(path.join(directory,'manifest.json'),'utf8'));
  check(manifest.manifest_version===3 && manifest.version===lock.version, 'real uBlock Origin Lite fixture matches the pinned MV3 release');
  const request = phase=>`fetch('/ads/!rotator/probe?phase=${phase}',{cache:'no-store'}).then(r=>r.text(),()=>null)`;
  check(await app.cdp.evaluate(app.page,request('before'))==='Flare vendor ad fixture', 'ad fixture reaches the server before installing uBlock Origin Lite');
  const hitsBefore = vendorAdHits;
  // Chromium can write indexed-rule caches into an unpacked extension tree.
  // Keep the verified source fixture immutable; each run owns its working copy.
  const workingCopy = path.join(root,'vendor-ubol');
  await fs.cp(directory,workingCopy,{recursive:true,force:false,errorOnExist:true});
  const loaded = await app.cdp.send('Extensions.loadUnpacked',{path:workingCopy});
  try {
    const installed = (await app.cdp.send('Extensions.getExtensions')).extensions.find(e=>e.id===loaded.id);
    check(installed?.enabled && installed.version===lock.version, 'Chromium loads the original uBlock Origin Lite package');
    const worker = await until(async()=>(await app.cdp.targets()).find(t=>t.type==='service_worker'&&t.url.startsWith(`chrome-extension://${loaded.id}/`)), 'uBlock Origin Lite worker');
    const session = await app.cdp.attachWorker(worker.targetId);
    check(await until(()=>app.cdp.evaluate(session, `chrome.declarativeNetRequest.getEnabledRulesets().then(r=>r.includes('easylist'))`),'vendor default EasyList'), 'uBlock Origin Lite enables its own default EasyList rules');
    check(await app.cdp.evaluate(app.page,request('blocked'))===null && vendorAdHits===hitsBefore, 'real uBlock Origin Lite blocks the ad fixture before any server request');
    check(await app.cdp.evaluate(app.page, `fetch('/ordinary-resource',{cache:'no-store'}).then(r=>r.ok)`), 'ordinary requests still work with the real ad blocker enabled');
  } finally {
    await app.cdp.send('Extensions.uninstall',{id:loaded.id});
  }
  check(await app.cdp.evaluate(app.page,request('after'))==='Flare vendor ad fixture' && vendorAdHits===hitsBefore+1, 'removing the real ad blocker restores the same request');
}
async function stop(state) {
  if (process.argv.includes('--menu-quit')) state.child.stdin.write('quit\n');
  else state.child.kill('SIGTERM');
  let timer;
  const result = await Promise.race([state.exit, new Promise(resolve=>{timer=setTimeout(()=>resolve(null),15000);})]);
  clearTimeout(timer);
  if (!result) { state.child.kill('SIGKILL'); await state.exit; throw new Error('Runtime did not close normally'); }
  state.cdp?.close(); logs.push(state.text); running = null;
  check(result[0] === 0 && state.text.includes('shutdown complete'),
    process.argv.includes('--menu-quit') ? 'application Quit handler closes all browsers before Chromium shutdown' : 'all browsers closed before Chromium shutdown');
}
async function crossGroupCase() {
  const app=await start(path.join(root,'cross-group-profile'),false);
  const status=async()=>(await nativeCommand(app,'status'))[0];
  const action=async fields=>nativeCommand(app,'ui '+JSON.stringify(fields));
  const initial=await until(async()=>{const r=await status();return r?.bindings.length===1?r:null;},'cross-group fixture window');
  const records=[initial.bindings[0].record], sessions=[app.page];
  for (let i=1;i<4;i++) {
    const url=origin+'/cross-group-'+i;
    const created=await layoutCommand(app,'createTab',initial.layoutWindow,{url,title:'Cross group '+i,select:false});
    records.push(created.id);
    await action({operation:'selectPage',record:created.id});
    const target=await until(async()=>(await app.cdp.targets()).find(t=>t.type==='page'&&t.url===url),'cross-group live page '+i);
    sessions.push(await app.cdp.attach(target.targetId));
  }
  for (const [i,session] of sessions.entries()) await app.cdp.evaluate(session,`window.flareCrossGroupIdentity=${JSON.stringify('pane-'+i)}`);
  const bindings=(await until(async()=>{const r=await status();return r.bindings.length===4?r:null;},'four cross-group bindings')).bindings;
  const nativeFor=record=>bindings.find(b=>b.record===record).native;
  const leaves=node=>node.tab?[node.tab]:(node.branch?.children||[]).flatMap(leaves);
  const sameMembers=(actual,expected)=>actual.length===expected.length&&expected.every(id=>actual.includes(id));
  const nativeLeaves=r=>r.nestedSplit.nodes.filter(n=>n.browser>0).map(n=>n.browser);
  try {
    for (const [source,target] of [[1,0],[3,2]]) {
      await action({operation:'splitPage',record:records[source],anchor:records[target],name:'right'});
      const r=await until(async()=>{const r=await status();return !r.pendingSplit&&sameMembers(nativeLeaves(r),[nativeFor(records[source]),nativeFor(records[target])])?r:null;},'cross-group initial pair '+target);
      check(r.nestedSplit.status===0&&r.nestedSplit.saved.groups.length===target/2+1,'cross-group fixture creates independent native and saved pair '+target);
    }
    const before=await status();
    console.log('CROSS_GROUP_EXPECTED_MOVE',JSON.stringify({source:records[0],anchor:records[2],before}));
    await action({operation:'splitPage',record:records[0],anchor:records[2],name:'bottom'});
    const moved=await until(async()=>{const r=await status();return !r.pendingSplit&&sameMembers(nativeLeaves(r),[records[0],records[2],records[3]].map(nativeFor))?r:null;},'EXPECTED cross-group move p0 from A into existing B yields three native panes');
    check(moved.nestedSplit.status===0,'cross-group move yields a valid native three-pane tree');
    check(moved.nestedSplit.saved.groups.length===1&&sameMembers(leaves(moved.nestedSplit.saved.groups[0].root),[records[0],records[2],records[3]]),'shared SplitDocument collapses source A and owns exactly target B three panes');
    check(bindings.every(b=>moved.bindings.some(a=>a.record===b.record&&a.native===b.native)),'cross-group move preserves all browser and saved-page UUID bindings');
    for (const [i,session] of sessions.entries()) check(await app.cdp.evaluate(session,`window.flareCrossGroupIdentity===${JSON.stringify('pane-'+i)}`),'cross-group move preserves live document '+i+' without reload');
    await action({operation:'selectPage',record:records[1]});
    const ordinary=await status();
    check(ordinary.nestedSplit.count===0&&!ordinary.nestedSplit.saved.groups.some(g=>leaves(g.root).includes(records[1])),'cross-group source survivor p1 becomes an ordinary page');
    await action({operation:'selectPage',record:records[2]});
    check(sameMembers(nativeLeaves(await status()),[records[0],records[2],records[3]].map(nativeFor)),'cross-group target B retains all three native panes after source selection');
    const originalB=before.nestedSplit.saved.groups.find(g=>leaves(g.root).includes(records[2]));
    const url=origin+'/cross-group-4';
    const fifth=await layoutCommand(app,'createTab',initial.layoutWindow,{url,title:'Cross group 4',select:false});
    records.push(fifth.id);
    await action({operation:'selectPage',record:fifth.id});
    const fifthTarget=await until(async()=>(await app.cdp.targets()).find(t=>t.type==='page'&&t.url===url),'fifth live pane');
    sessions.push(await app.cdp.attach(fifthTarget.targetId));
    await app.cdp.evaluate(sessions[4],'window.flareCrossGroupIdentity="pane-4"');
    const fifthBinding=await until(async()=>(await status()).bindings.find(b=>b.record===fifth.id),'fifth native binding');
    bindings.push(fifthBinding);
    await action({operation:'splitPage',record:records[4],anchor:records[1],name:'right'});
    await until(async()=>sameMembers(nativeLeaves(await status()),[records[1],records[4]].map(nativeFor)),'new destination pair');
    await action({operation:'splitPage',record:records[0],anchor:records[1],name:'bottom'});
    const pruned=await until(async()=>{const r=await status();return !r.pendingSplit&&sameMembers(nativeLeaves(r),[records[0],records[1],records[4]].map(nativeFor))?r:null;},'cross-group move preserves a multi-pane source');
    const remainingB=pruned.nestedSplit.saved.groups.find(g=>g.id===originalB.id);
    check(remainingB&&isDeepStrictEqual(remainingB,originalB),'source group preserves its ID, branch identities and weights after pruning the moved leaf');
    check(pruned.nestedSplit.saved.groups.length===2,'cross-group move retains both nonempty groups');
    check(bindings.every(b=>pruned.bindings.some(a=>a.record===b.record&&a.native===b.native)),'second cross-group move retains all five live browser identities');
    for(const [i,session] of sessions.entries()) check(await app.cdp.evaluate(session,`window.flareCrossGroupIdentity===${JSON.stringify('pane-'+i)}`),'second move retains document '+i);
    await action({operation:'selectPage',record:records[2]});
    check(sameMembers(nativeLeaves(await status()),[records[2],records[3]].map(nativeFor)),'pruned source still renders its two retained native pages');

  } catch (error) {
    console.error('CROSS_GROUP_DIAGNOSTIC',JSON.stringify({records,bindings,status:await status(),layout:await layoutCommand(app,'snapshot',initial.layoutWindow)}));
    throw error;
  }
  await stop(app);
}


async function clipboardCase() {
  const probeBinary = path.join(root,'clipboard-probe');
  const compiled = spawnSync('swiftc',['-parse-as-library',path.join(project,'Tools/fixtures/clipboard-probe.swift'),'-o',probeBinary],{encoding:'utf8'});
  assert.equal(compiled.status,0,'clipboard probe must compile before accessing the clipboard: '+compiled.stderr);
  const probe = spawn(probeBinary,[],{stdio:['pipe','pipe','inherit']});
  let partial = ''; const replies = [];
  probe.stdout.on('data',chunk=>{partial+=chunk;const lines=partial.split('\n');partial=lines.pop();for(const line of lines) replies.push(JSON.parse(line));});
  const request = async (operation,text) => {
    probe.stdin.write(JSON.stringify({operation,...(text===undefined?{}:{text})})+'\n');
    const deadline = Date.now()+10000;
    while (Date.now()<deadline) {
      // Restoration must still run after SIGINT/SIGTERM aborts the runtime test.
      if (operation!=='restore') interruption.signal.throwIfAborted();
      const reply = replies.shift(); if (reply) return reply;
      if (probe.exitCode!==null) throw new Error('Clipboard probe exited before '+operation);
      await delay(20);
    }
    throw new Error('Clipboard probe timed out: '+operation);
  };
  let snapshotted = false;
  try {
    snapshotted = (await request('snapshot')).ok;
    check(snapshotted,'clipboard probe snapshots every item and type in memory before any fixture write');
    const app = await start(path.join(root,'clipboard-profile'),false);
    const status = async()=>(await nativeCommand(app,'status'))[0];
    const action = async fields=>nativeCommand(app,'ui '+JSON.stringify(fields));
    await until(async()=>{const r=await status();return r?.bindings.length===1?r:null;},'clipboard selected browser');
    const fixtureURL = origin+'/clipboard?fixture=1#part';
    const title = 'Flare [clipboard]\\ title';
    await app.cdp.send('Page.navigate',{url:fixtureURL},app.page);
    await until(()=>app.cdp.evaluate(app.page,`location.href===${JSON.stringify(fixtureURL)}&&document.readyState==='complete'`),'clipboard fixture load');
    await app.cdp.evaluate(app.page,`document.title=${JSON.stringify(title)}`);
    // CEF delivers the title asynchronously; no title is injected into the action payload.
    await delay(300);
    const expected = {
      address:fixtureURL,
      markdown:String.raw`[Flare \[clipboard\]\\ title](<${fixtureURL}>)`,
      quote:`> ${title}\n> ${fixtureURL}`
    };
    for (const name of ['address','markdown','quote']) {
      check((await request('ready')).ok,'clipboard ownership remains with the fixture before '+name+' copy');
      await action({operation:'copyPageLink',name});
      check((await request('expect',expected[name])).ok,'selected-browser '+name+' copy reaches the system clipboard through the production native action');
    }
    const destination = origin+'/clipboard-pasted?exact=1#go';
    check((await request('seed',destination)).ok,'probe seeds only the generated Paste and Go fixture');
    await action({operation:'pasteAndGo'});
    check(await until(()=>app.cdp.evaluate(app.page,`location.href===${JSON.stringify(destination)}`),'Paste and Go exact destination'),'Paste and Go navigates the selected live browser to the exact fixture URL');
    check((await request('expect',destination)).ok,'Paste and Go leaves clipboard text unchanged');
    await app.cdp.send('Page.navigate',{url:'about:blank'},app.page);
    await until(()=>app.cdp.evaluate(app.page,`location.href==='about:blank'`),'blank clipboard fixture');
    check((await request('ready')).ok,'clipboard ownership remains with the fixture before rejected copy');
    await action({operation:'copyPageLink',name:'address'});
    check((await request('expect',destination)).ok,'blank-page copy rejects the address without overwriting clipboard fixture');
    check((await status()).problem==='This page has no address to copy.','blank-page copy reports its failure through workspace feedback');
    await stop(app);
  } finally {
    try {
      if (snapshotted) {
        const restored = await request('restore');
        console.log(restored.ok?'PASS restored original clipboard items and types':'Clipboard restoration skipped because clipboard ownership changed');
      }
    } finally {
      // EOF is also a restoration path if the protocol request failed.
      probe.stdin.end();
      if (probe.exitCode===null) await once(probe,'exit');
    }
  }
}

try {
  check(spawnSync(binary, [], {encoding:'utf8'}).status === 2, 'data root is required');
  const unowned = path.join(root,'unowned');
  await fs.mkdir(unowned); await fs.writeFile(path.join(unowned,'sentinel'),'preserve');
  check(spawnSync(binary, [`--flare-data-root=${unowned}`], {encoding:'utf8'}).status === 2, 'nonempty unowned data root is refused');
  check((await fs.readdir(unowned)).join() === 'sentinel', 'refused profile is not modified');
  const forbidden = path.join(root,'forbidden');
  check(spawnSync(binary, [`--flare-data-root=${forbidden}`,'--no-sandbox'], {encoding:'utf8'}).status === 2, 'sandbox override is refused');
  check(await fs.stat(forbidden).then(()=>false,()=>true), 'refused override creates no profile');
  if (clipboardOnly) {
    await clipboardCase();
    console.log(`OK: ${checks} focused clipboard runtime checks`);
  } else if (crossGroupOnly) {
    await crossGroupCase();
    console.log(`OK: ${checks} focused cross-group runtime checks`);
  } else if (process.argv.includes('--store-only')) {
    if (!native || !process.argv.includes('--store-install')) throw new Error('--store-only requires --native --store-install');
    const profile=path.join(root,'store-only-profile');
    let app=await start(profile,false);
    await app.cdp.send('Page.navigate',{url:'https://chromewebstore.google.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh?hl=en'},app.page);
    await until(()=>app.cdp.evaluate(app.page,"location.hostname==='chromewebstore.google.com' && document.readyState==='complete' && document.body?.innerText.includes('uBlock Origin Lite')"),'Store detail page',30000);
    console.log('STORE_INSTALL_REQUESTED: awaiting normal Chromium confirmation');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'installStoreItem'}));
    const result=await until(async()=>{const r=(await nativeCommand(app,'status')).find(r=>r.problem);return r?.problem||null;},'native Store install result',120000);
    console.log('STORE_INSTALL_RESULT '+result);
    check(result==='Extension installed.','native Store installation completes through Chromium');
    await stop(app);
    app=await start(profile,false);
    const target=await app.cdp.send('Target.createTarget',{url:'chrome://extensions/'});
    const inspect=await app.cdp.attach(target.targetId);
    check(await until(()=>app.cdp.evaluate(inspect,"chrome.developerPrivate?.getExtensionsInfo({includeDisabled:true,includeTerminated:true}).then(r=>r.some(e=>e.id==='ddkjiahejlhfcafbddmgiahcphecmpfh'&&e.state==='ENABLED'))"),'Store installation persists'),'Store extension remains enabled after restart');
    await stop(app);
    console.log(`OK: ${checks} Chromium Store installation checks`);
  } else if (managerOnly) {
    const profile = path.join(root,'manager-profile');
    let app = await start(profile,false);
    check(!app.child.spawnargs.includes('--enable-unsafe-extension-debugging'),'manager run never enables unsafe extension debugging');
    await app.cdp.send('Page.navigate',{url:'chrome://extensions/'},app.page);
    await until(()=>app.cdp.evaluate(app.page,"location.protocol==='chrome:' && typeof chrome.developerPrivate?.getExtensionsInfo==='function'"),'Chrome extension manager');
    check(true,'normal Chrome extension manager is available without unsafe extension debugging');
    await until(()=>app.cdp.evaluate(app.page,"!!document.querySelector('extensions-manager')?.shadowRoot?.querySelector('extensions-toolbar')?.shadowRoot?.querySelector('#devMode')"),'manager toolbar renders');
    await app.cdp.evaluate(app.page,"document.querySelector('extensions-manager').shadowRoot.querySelector('extensions-toolbar').shadowRoot.querySelector('#devMode').click();true");
    await until(()=>app.cdp.evaluate(app.page,"document.querySelector('extensions-manager')?.shadowRoot?.querySelector('extensions-toolbar')?.inDevMode===true"),'developer mode reaches the manager UI');
    await nativeCommand(app,'select-extension-folder '+extension);
    await app.cdp.evaluate(app.page,"document.querySelector('extensions-manager').shadowRoot.querySelector('extensions-toolbar').shadowRoot.querySelector('#loadUnpacked').click();true");
    const installed = await until(()=>app.cdp.evaluate(app.page,"chrome.developerPrivate.getExtensionsInfo({includeDisabled:true,includeTerminated:true}).then(r=>r.find(e=>e.name==='Flare Smoke'))"),'extension manager folder install');
    check(installed.state==='ENABLED'&&installed.location==='UNPACKED','Load Unpacked installs the fixture through the normal extension manager');
    check(app.text.includes('fixture extension folder selected'),'fixture substitutes only the folder selection in the real chooser callback');
    const extensionID = installed.id;
    const regularTarget = await app.cdp.send('Target.createTarget',{url:origin+'/manager-test'});
    const regular = await app.cdp.attach(regularTarget.targetId);
    check(await until(()=>app.cdp.evaluate(regular,"document.documentElement.dataset.flareExtension==='true'"),'normally installed content script'),'manager-installed extension runs on its allowed site');
    const worker = await until(async()=>(await app.cdp.targets()).find(t=>t.type==='service_worker'&&t.url===`chrome-extension://${extensionID}/worker.js`),'installed extension worker');
    const workerSession = await app.cdp.attachWorker(worker.targetId);
    await app.cdp.evaluate(workerSession,"chrome.storage.local.set({managerProof:'persistent-install'}).then(()=>true)");
    await app.cdp.evaluate(app.page,`chrome.management.setEnabled(${JSON.stringify(extensionID)},false)`);
    await app.cdp.send('Page.reload',{},regular);
    check(await until(()=>app.cdp.evaluate(regular,"document.readyState==='complete'&&document.documentElement.dataset.flareExtension===undefined"),'disabled extension after reload'),'manager disable removes extension execution on the next load');
    await app.cdp.evaluate(app.page,`chrome.management.setEnabled(${JSON.stringify(extensionID)},true)`);
    await app.cdp.send('Page.reload',{},regular);
    check(await until(()=>app.cdp.evaluate(regular,"document.documentElement.dataset.flareExtension==='true'"),'re-enabled content script'),'manager enable restores the same extension');
    await app.cdp.evaluate(app.page,`chrome.developerPrivate.updateExtensionConfiguration({extensionId:${JSON.stringify(extensionID)},hostAccess:chrome.developerPrivate.HostAccess.ON_CLICK})`);
    await app.cdp.send('Page.reload',{},regular);
    check(await until(()=>app.cdp.evaluate(regular,"document.readyState==='complete'&&document.documentElement.dataset.flareExtension===undefined"),'withheld site access'),'withholding site access prevents automatic content-script execution');
    await app.cdp.evaluate(app.page,`chrome.developerPrivate.updateExtensionConfiguration({extensionId:${JSON.stringify(extensionID)},hostAccess:chrome.developerPrivate.HostAccess.ON_ALL_SITES})`);
    await app.cdp.send('Page.reload',{},regular);
    check(await until(()=>app.cdp.evaluate(regular,"document.documentElement.dataset.flareExtension==='true'"),'restored site access'),'restoring site access restores content-script execution');
    await stop(app);
    app = await start(profile,false);
    check(await until(()=>app.cdp.evaluate(app.page,"document.documentElement.dataset.flareExtension==='true'"),'persistent extension on restart'),'normally installed extension loads automatically after restart without a debug reload');
    const restartedWorker = await until(async()=>(await app.cdp.targets()).find(t=>t.type==='service_worker'&&t.url===`chrome-extension://${extensionID}/worker.js`),'persistent worker identity');
    const restartedSession = await app.cdp.attachWorker(restartedWorker.targetId);
    check(await app.cdp.evaluate(restartedSession,"chrome.storage.local.get('managerProof').then(v=>v.managerProof==='persistent-install')"),'normal installation retains its extension identity and stored data');
    const managerTarget = await app.cdp.send('Target.createTarget',{url:'chrome://extensions/'});
    const manager = await app.cdp.attach(managerTarget.targetId);
    await until(()=>app.cdp.evaluate(manager,"typeof chrome.developerPrivate?.getExtensionsInfo==='function'"),'restarted extension manager');
    // A different caller cannot suppress Chrome's uninstall confirmation.
    // The owned fixture can self-uninstall; this proves registry cleanup but
    // does not establish acceptance of the separate manager confirmation UI.
    const removal = app.cdp.evaluate(restartedSession,"chrome.management.uninstallSelf({showConfirmDialog:false})").catch(error=>error.message);
    check(await until(()=>app.cdp.evaluate(manager,`chrome.developerPrivate.getExtensionsInfo({includeDisabled:true,includeTerminated:true}).then(r=>!r.some(e=>e.id===${JSON.stringify(extensionID)}))`),'self-uninstall removes registry entry'),'fixture self-uninstall removes its persistent registration');
    await removal;
    await app.cdp.send('Page.reload',{},app.page);
    check(await until(()=>app.cdp.evaluate(app.page,"document.readyState==='complete'&&document.documentElement.dataset.flareExtension===undefined"),'uninstalled content script'),'uninstall stops execution on subsequent page loads');
    await stop(app);
    app = await start(profile,false);
    check(await until(()=>app.cdp.evaluate(app.page,"document.readyState==='complete'&&document.documentElement.dataset.flareExtension===undefined"),'uninstall survives restart'),'removed extensions do not return after restart');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'command',command:'IDC_EXTENSIONS_SUBMENU_VISIT_CHROME_WEB_STORE'}));
    check(await until(async()=>(await app.cdp.targets()).some(t=>t.type==='page'&&t.url.startsWith('https://chromewebstore.google.com/')),'native Chrome Web Store command'),'shared sidebar routes the Chrome Web Store command to Chromium');
    if (process.argv.includes('--store-probe')) {
      const storeTarget=(await app.cdp.targets()).find(t=>t.type==='page'&&t.url.startsWith('https://chromewebstore.google.com/'));
      const storeSession=await app.cdp.attach(storeTarget.targetId);
      await app.cdp.send('Page.navigate',{url:'https://chromewebstore.google.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh?hl=en'},storeSession);
      await until(()=>app.cdp.evaluate(storeSession,"location.pathname.includes('ddkjiahejlhfcafbddmgiahcphecmpfh') && document.readyState==='complete' && document.body?.innerText.includes('uBlock Origin Lite')"),'Web Store page completes');
      const installEnabled=await until(()=>app.cdp.evaluate(storeSession,"[...document.querySelectorAll('button')].some(b=>b.innerText==='Add to Chrome'&&!b.disabled)"),'Store install action enables',12000).catch(()=>false);
      console.log('STORE_INSTALL_ENABLED '+installEnabled);
      console.log('STORE_IDENTITY '+JSON.stringify(await app.cdp.evaluate(storeSession,`(async()=>({ua:navigator.userAgent,brands:navigator.userAgentData?.brands,status:await new Promise(resolve=>chrome.webstorePrivate.getExtensionStatus('ddkjiahejlhfcafbddmgiahcphecmpfh',s=>resolve({value:s,error:chrome.runtime?.lastError?.message}))),version:await new Promise(resolve=>chrome.webstorePrivate.getFullChromeVersion(v=>resolve(v)))}))()`)));
      console.log('STORE_APIS '+JSON.stringify(await app.cdp.evaluate(storeSession,"Object.keys(chrome.webstorePrivate||{})")));
      console.log('STORE_PROBE '+JSON.stringify(await app.cdp.evaluate(storeSession,`({url:location.href,title:document.title,ready:document.readyState,webstorePrivate:typeof chrome.webstorePrivate,webstore:typeof chrome.webstore,buttons:[...document.querySelectorAll('button')].slice(0,30).map(b=>({text:b.innerText,disabled:b.disabled})),text:document.body.innerText.slice(0,1800)})`)));
      if (process.argv.includes('--store-install')) {
        console.log('STORE_INSTALL_REQUESTED: awaiting normal Chromium confirmation');
        await nativeCommand(app,'ui '+JSON.stringify({operation:'installStoreItem'}));
        const outcome=await until(async()=>{const r=(await nativeCommand(app,'status')).find(r=>r.problem);return r?.problem||null;},'native Store install result',120000);
        console.log('STORE_INSTALL_RESULT '+outcome);
        check(outcome==='Extension installed.','native Store installation completes through Chromium');
        await stop(app);
        app=await start(profile,false);
        const inspectTarget=await app.cdp.send('Target.createTarget',{url:'chrome://extensions/'});
        const inspect=await app.cdp.attach(inspectTarget.targetId);
        check(await until(()=>app.cdp.evaluate(inspect,"chrome.developerPrivate?.getExtensionsInfo({includeDisabled:true,includeTerminated:true}).then(r=>r.some(e=>e.id==='ddkjiahejlhfcafbddmgiahcphecmpfh'&&e.state==='ENABLED'))"),'Store installation survives restart'),'Store extension remains enabled after restart');
      }

    }

    await stop(app);
    console.log(`OK: ${checks} Chromium extension manager checks`);
  } else if (transferOnly) {
    const profile = path.join(root,'transfer-profile');
    const bookmarks = path.join(root,'Brave Bookmarks');
    const source = JSON.stringify({roots:{bookmark_bar:{type:'folder',children:[{type:'url',name:'Imported <page>',url:origin+'/imported?q=1&b=2#part'}]}}});
    await fs.writeFile(bookmarks,source);
    let app = await start(profile,false);
    let report = await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r?.bindings.length===1 ? r : null;},'transfer window registration');
    const window = report.layoutWindow, home = report.workspace;
    await app.cdp.evaluate(app.page,'window.flareImportMarker=42;true');
    const preview = await layoutCommand(app,'previewImportFile',window,{path:bookmarks});
    check(preview.importPreview.spaces===1 && preview.importPreview.pages===1,'packaged Chromium previews bookmark files through the original reader');
    check((await nativeCommand(app,'status'))[0].ids.length===1,'preview does not fabricate live Chromium pages');
    const committed = await layoutCommand(app,'commitImport',window,{token:preview.importPreview.token});
    const space = committed.layout.workspaces.find(w=>w.id!==home);
    const page = space.pinned[0].folder.children[0].page;
    check(committed.importReport.pages===1 && page.title==='Imported <page>','import commit keeps original titles in a shared pinned folder');
    check((await fs.readFile(bookmarks,'utf8'))===source,'runtime import leaves the selected source file unchanged');
    const initialExport = await layoutCommand(app,'exportBookmarks',window);
    check(initialExport.bookmarksHTML.includes('Imported &lt;page&gt;'),'export escapes the imported source title before the page is visited');
    await until(async()=>(await nativeCommand(app,'status'))[0].spaces.some(s=>s.id===space.id),'imported Space reaches the shared SwiftUI sidebar');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'selectWorkspace',workspace:space.id}));
    await nativeCommand(app,'ui '+JSON.stringify({operation:'selectPage',record:page.id}));
    report = await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r?.selectedPage===page.id && r.bindings.some(b=>b.record===page.id) ? r : null;},'imported pin opens as an identified native page');
    await until(async()=>(await app.cdp.targets()).some(t=>t.url===origin+'/imported?q=1&b=2#part'),'imported address loads');
    check(report.workspace===space.id,'imported Space and page selection use their domain identities');
    check(await app.cdp.evaluate(app.page,'window.flareImportMarker')===42,'import and saved-page opening preserve the original live page without reload');
    const exported = await layoutCommand(app,'exportBookmarks',window);
    check(exported.bookmarksHTML.includes('/imported?q=1&amp;b=2#part'),'packaged export returns standard escaped bookmark HTML');
    await stop(app);
    app = await start(profile,false,true);
    report = await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r?.selectedPage===page.id ? r : null;},'imported page restores after restart');
    const restored = await layoutCommand(app,'snapshot',window);
    check(restored.layout.workspaces.some(w=>w.id===space.id)&&report.bindings[0].record===page.id,'imported Space and page identities survive Chromium restart');
    check((await layoutCommand(app,'exportBookmarks',window)).bookmarksHTML.includes('/imported?q=1&amp;b=2#part'),'exported bookmark content survives restart');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'importData'}));
    check(await until(()=>app.text.includes('import window opened'),'native import form opens'),'shared SwiftUI import form opens from its typed native action');
    await stop(app);
    console.log(`OK: ${checks} Chromium browser transfer runtime checks`);
  } else if (autofillOnly) {
    const app = await start(path.join(root,'autofill-profile'),false);
    await until(async()=>{const r=await nativeCommand(app,'status');return r.length===1 && r[0].layoutWindow ? r : null;},'native window');
    await autofillCase(app,{profiles:!viewsOnly});
    await stop(app);
    console.log(`OK: ${checks} Chromium autofill runtime checks`);
  } else if (viewsOnly) {
    // Flare's own Views window (--flare-tabbed-views). These checks hold on stock CEF; keeping new tabs in the window
    // needs the patched CEF and is not checked here.
    const profile = path.join(root,'views-profile');
    const app = await start(profile,false);
    check(app.text.includes('runtime=chrome'),'the Views window hosts a Chrome-style page');
    check(await until(()=>app.text.includes('views window shown'),'views window'),'Flare creates its own CEF Views window');
    check(await until(()=>app.text.includes('sidebar embedded in the views window'),'embedded sidebar'),'the SwiftUI sidebar is embedded in the window, not a side panel');
    let report = (await nativeCommand(app,'status'))[0];
    check(report.embedded && report.swiftui && report.sidebar===242 && report.rows===1,'the native shell reports one embedded 242-point sidebar');
    // The first document used to paint the window's dark backing and was reloaded once to fix it; the engine now paints it white
    // by itself, so the page must still be its original navigation (a reload reports type 'reload').
    check(await app.cdp.evaluate(app.page,"performance.getEntriesByType('navigation')[0].type")==='navigate','the first document is the original navigation, not a repainting reload');
    // Flare's frame, as in the WebKit app: the page card is inset 5 points from the window edges (0 beside the sidebar); with the sidebar hidden the top strip keeps the page 5 points clear of each side.
    const pageWidth = () => app.cdp.evaluate(app.page,'window.innerWidth');
    const full = report.window;
    check(await until(async()=>Math.abs(await pageWidth()-(full-247))<=1,'page width beside the sidebar'),'the page is laid out in Flare\'s card beside the sidebar, not under it');
    await nativeCommand(app,'toggle');
    report = (await nativeCommand(app,'status'))[0];
    check(report.sidebar===0 && await until(async()=>Math.abs(await pageWidth()-(full-10))<=1,'page width without sidebar'),'hiding the sidebar gives the card the whole window less the strip\'s 5-point side insets');
    await nativeCommand(app,'toggle');
    check(await until(async()=>Math.abs(await pageWidth()-(full-247))<=1,'page width with sidebar again'),'showing the sidebar again reserves its width');
    {
      // With the sidebar collapsed, the pointer at the window's left edge reveals it over the page (no layout
      // change), and it goes shortly after the pointer leaves it. Pointer positions are given to the same rule the real
      // mouse-moved events use; the physical pointer is not moved.
      const peeking = async()=>(await nativeCommand(app,'status'))[0].peek;
      try {
        await nativeCommand(app,'toggle');
        check(await until(async()=>(await nativeCommand(app,'status'))[0].sidebar===0,'collapsed for peek'),'the sidebar collapses before the edge check');
        await nativeCommand(app,'peek 300 300');
        check(!(await peeking()),'the pointer in the page does not reveal the collapsed sidebar');
        await nativeCommand(app,'peek 3 300');
        check(await peeking(),'the pointer at the left edge reveals the collapsed sidebar');
        check((await nativeCommand(app,'status'))[0].sidebar===0 && await until(async()=>Math.abs(await pageWidth()-(full-10))<=1,'peek keeps layout'),'the revealed sidebar floats over the page without resizing it');
        await nativeCommand(app,'peek 100 400');
        await new Promise(r=>setTimeout(r,500));
        check(await peeking(),'the revealed sidebar stays while the pointer is inside it');
        await nativeCommand(app,'peek 600 400');
        check(await until(async()=>!(await peeking()),'peek hides'),'the revealed sidebar hides after the pointer leaves it');
      } finally {
        if ((await nativeCommand(app,'status'))[0].sidebar===0) await nativeCommand(app,'toggle');
      }
      check(await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r.sidebar===242&&!r.peek;},'sidebar restored after peek'),'showing the sidebar ends any reveal');
    }
    check(report.window===full,'the window keeps its frame when the sidebar changes');
    // A wider sidebar gives the page card less room, and the window's frame stays.
    await nativeCommand(app,'ui '+JSON.stringify({operation:'setSidebarWidth',width:300}));
    check(await until(async()=>Math.abs(await pageWidth()-(full-305))<=1 && (await nativeCommand(app,'status'))[0].sidebar===300,'wider sidebar'),'a wider sidebar takes room from the page card, and the window keeps its frame');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'setSidebarWidth',width:240}));
    check(await until(async()=>Math.abs(await pageWidth()-(full-245))<=1,'sidebar back to 240'),'the page card returns when the sidebar returns to 240 points');
    // Full screen with the sidebar hidden fills the screen with the page; with it shown, Flare's frame stays.
    const fullScreenReport = async()=>(await nativeCommand(app,'status'))[0];
    try {
    await nativeCommand(app,'fullscreen');
    check(await until(async()=>(await fullScreenReport()).fullScreen===true,'full screen'),'the window enters full screen');
    report = await fullScreenReport();
    check(!report.immersive && report.pageSize[0]<report.windowSize[0],'full screen with the sidebar showing keeps Flare\'s frame around the page');
    await nativeCommand(app,'toggle');
    // The fixture is a local host, so the Developer Mode bar (26 points) sits across the top and the page starts below it.
    check(await until(async()=>{const r=await fullScreenReport();return r.immersive===true && Math.abs(r.pageSize[0]-r.windowSize[0])<=1 && r.pageSize[1]<=r.windowSize[1] && r.windowSize[1]-r.pageSize[1]<=40+26;},'immersive page'),'full screen with the sidebar hidden gives the page the whole width, below the docked top strip');
    await nativeCommand(app,'toggle');
    check(await until(async()=>{const r=await fullScreenReport();return r.immersive===false && r.pageSize[0]<r.windowSize[0];},'frame back'),'showing the sidebar in full screen brings Flare\'s frame back');
    await nativeCommand(app,'fullscreen');
    check(await until(async()=>(await fullScreenReport()).fullScreen===false,'left full screen'),'the window leaves full screen');
    } finally {
      // Never leave the user's Mac with a full-screen Flare window, even when a check above failed.
      if ((await fullScreenReport().catch(()=>({})))?.fullScreen) {
        await nativeCommand(app,'fullscreen').catch(()=>{});
        await until(async()=>(await fullScreenReport()).fullScreen===false,'left full screen after failure').catch(()=>{});
      }
    }
    // Flare's command bar, opened from the page bar's address, ranked by the WebKit app's engine.
    await nativeCommand(app,'command-bar 0 reload');
    check(await until(()=>/command bar results: [^\n]*Reload/.test(app.text),'command bar results'),'the command bar lists Flare\'s commands for what is typed');
    const target = origin+'/report';
    await nativeCommand(app,'command-bar 1 '+target);
    check(await until(()=>app.cdp.evaluate(app.page,`location.href===${JSON.stringify(target)}`),'command bar navigation'),'Return in the command bar opens the typed address in the current tab');
    // Flare's find bar in Flare's own window. CEF does the matching; the count and position are the engine's.
    {
      const findCommand = async command => { app.child.stdin.write(command+'\n'); return until(()=>app.layoutReports.shift(),command); };
      const findState = async (wanted,label) => until(async()=>{const r=await findCommand('find-state');return r.find && wanted(r.find) ? r.find : null;},label);
      const scrollY = () => app.cdp.evaluate(app.page,'Math.round(scrollY)');
      await nativeCommand(app,'command-bar 1 '+origin+'/find');
      await until(()=>app.cdp.evaluate(app.page,`location.pathname==='/find' && document.readyState==='complete'`),'find fixture');
      try {
        let bar = (await findCommand('find show')).find;
        check(bar?.visible===true && bar.query==='' && bar.status==='idle' && bar.label===null,'⌘F\'s command opens Flare\'s find bar, empty, in Flare\'s window');
        bar = await findState(f=>f.frame[2]>0,'find bar laid out');
        check(Math.abs(bar.frame[0]+bar.frame[2]-(bar.page[0]+bar.page[2]))<=1 && Math.abs(bar.frame[1]-bar.page[1])<=1 && bar.frame[0]>=bar.page[0],
          `the bar sits at the top trailing corner of the page (bar ${bar.frame.map(Math.round)}; page ${bar.page.map(Math.round)})`);
        await findCommand('find query needle');
        bar = await findState(f=>f.status==='found' && f.label!==null,'first find result');
        check(bar.label==='1 of 3' && bar.count===3 && bar.index===1,`typing finds the first of three matches, without regard to case (${bar.label})`);
        const top = await scrollY();
        await findCommand('find next');
        bar = await findState(f=>f.index===2,'second match');
        check(bar.label==='2 of 3' && await until(async()=>await scrollY()>top+900,'scrolled to the second match'),'⌘G moves to the second match and the page scrolls to it');
        await findCommand('find next');
        await findState(f=>f.index===3,'third match');
        await findCommand('find next');
        bar = await findState(f=>f.index===1,'wrap forward');
        check(bar.label==='1 of 3' && await until(async()=>await scrollY()<900,'scrolled back to the first match'),'⌘G on the last match wraps to the first');
        await findCommand('find previous');
        bar = await findState(f=>f.index===3,'wrap backward');
        check(bar.label==='3 of 3','⇧⌘G on the first match wraps to the last');
        // ⌘F again keeps the highlighted match (the WebKit app restarts from the selection's start).
        await findCommand('find previous');
        await findState(f=>f.index===2,'second match again');
        await findCommand('find show');
        await delay(600);
        bar = (await findCommand('find-state')).find;
        check(bar.visible && bar.label==='2 of 3',`opening the bar again stays on the highlighted match (${bar.label})`);
        // The sidebar's Find command (Chrome's IDC_FIND) is Flare's bar too, and typing more keeps a match that still fits.
        await nativeCommand(app,'ui '+JSON.stringify({operation:'command',command:'IDC_FIND'}));
        await findCommand('find query needle h');
        bar = await findState(f=>f.query==='needle h' && f.status==='found' && f.label!==null,'longer text');
        check(bar.label==='2 of 3',`typing more keeps the current match while it still fits (${bar.label})`);
        await findCommand('find query zebra crossing');
        bar = await findState(f=>f.status==='notFound','not found');
        check(bar.label===null && bar.count===0,'text that is not in the page reads as not found, with no count');
        // ⌘E: the page's selected text becomes the search.
        await app.cdp.evaluate(app.page,`getSelection().selectAllChildren(document.getElementById('pick')),String(getSelection())`);
        await findCommand('find selection');
        bar = await findState(f=>f.query==='haystack words' && f.status==='found' && f.label!==null,'selection search');
        check(bar.label==='1 of 1','Use Selection for Find searches the page\'s selected text');
        bar = (await findCommand('find close')).find;
        check(bar.visible===false && bar.status==='idle','Escape\'s action closes the bar and ends the search');
        // ⌘L reaches Chromium as IDC_FOCUS_LOCATION when a page has focus: it opens Flare's command bar on the page's address, not a new tab.
        await nativeCommand(app,'ui '+JSON.stringify({operation:'command',command:'IDC_FOCUS_LOCATION'}));
        // The palette closes again at once in this unfocused test window (its field cancels without key focus), so the proof is the
        // request it received: the page's address as the query, and not the new-tab flavour.
        const located = await until(async()=>{const r=(await findCommand('find-state')).find?.palette;return r?.query?.startsWith(origin) ? r : null;},'command bar request from Open Location');
        check(located.newTab===false,`Open Location asks the command bar for the current page's address, not a new tab (${located.query})`);
        await findCommand('find show'); await findCommand('find close');
        check(await until(()=>app.cdp.evaluate(app.page,`String(getSelection())===''`),'highlight cleared'),'closing clears the search\'s highlight from the page');
      } finally {
        await findCommand('find close').catch(()=>{});
        await nativeCommand(app,'command-bar 1 '+target);
        await until(()=>app.cdp.evaluate(app.page,`location.href===${JSON.stringify(target)}`),'page restored after find checks');
      }
    }
    if (process.argv.includes('--patched-cef')) {
      // Needs Flare's CEF patches (cef-patches/): pages are tabs of one Chrome Browser inside Flare's window.
      const firstID = report.ids[0];
      // New Tab opens the command bar; what it opens becomes the new tab (as ⌘T then Return does).
      await nativeCommand(app,'command-bar 1 +'+origin+'/second');
      report = await until(async()=>{const r=await nativeCommand(app,'status');return r.length===1 && r[0].rows===2 ? r[0] : null;},'second page in the Flare window');
      check(report.embedded && report.ids.length===2,'a new page opens as a tab inside Flare\'s window, not in a new window');
      const secondID = report.ids.find(id=>id!==firstID);
      const other = await until(async()=>(await app.cdp.targets()).find(t=>t.type==='page' && t.targetId!==app.pageTarget && !t.url.startsWith('devtools')),'second page target');
      const second = await app.cdp.attach(other.targetId);
      const visible = session => app.cdp.evaluate(session,'document.visibilityState');
      await nativeCommand(app,'focus '+firstID);
      check(await until(async()=>await visible(app.page)==='visible' && await visible(second)==='hidden','first page shown').catch(async error=>{
        console.error('FOCUS_DIAGNOSTIC',JSON.stringify({first:await visible(app.page),second:await visible(second),firstURL:await app.cdp.evaluate(app.page,'location.href'),secondURL:await app.cdp.evaluate(second,'location.href'),targets:await app.cdp.targets(),native:await nativeCommand(app,'status')}));throw error;
      }),'selecting the first page shows it and hides the other');
      await nativeCommand(app,'focus '+secondID);
      check(await until(async()=>await visible(second)==='visible' && await visible(app.page)==='hidden','second page shown'),'selecting the second page switches the window to it');
      check(Math.abs(await app.cdp.evaluate(second,'window.innerWidth')-(full-245))<=1,'a switched-to page is laid out beside the sidebar too');
      // The first page owns the window's CefBrowserView; closing it must leave the window and the other page.
      await nativeCommand(app,'focus '+firstID);
      await nativeCommand(app,'close-current');
      report = await until(async()=>{const r=await nativeCommand(app,'status');return r.length===1 && r[0].rows===1 && r[0].ids[0]===secondID ? r[0] : null;},'window after closing the first page');
      check(report.embedded,'closing the first page keeps Flare\'s window with the remaining page');
      check(await until(async()=>await visible(second)==='visible' && Math.abs(await app.cdp.evaluate(second,'window.innerWidth')-(full-245))<=1,'remaining page shown'),'the remaining page is shown beside the sidebar');
      // ⌘T's command bar: what is chosen opens in a new tab of Flare's window.
      const newTabURL = origin+'/tab1';
      await nativeCommand(app,'command-bar 1 +'+newTabURL);
      report = await until(async()=>{const r=await nativeCommand(app,'status');return r.length===1 && r[0].rows===2 ? r[0] : null;},'command bar new tab');
      check(report.ids.includes(secondID) && await until(async()=>(await app.cdp.targets()).some(t=>t.type==='page' && t.url===newTabURL),'new tab address'),'the command bar in new-tab mode opens the address in a new tab of Flare\'s window');
    }
    await stop(app);
    if (process.argv.includes('--patched-cef')) {
      // Chrome features that rely on the Browser window, with the fixture extension, in Flare's window.
      const ext = await start(path.join(root,'views-extension-profile'),true);
      const worker = await until(async()=>(await ext.cdp.targets()).find(t=>t.type==='service_worker'&&t.url===`chrome-extension://${ext.fixtureID}/worker.js`),'extension worker');
      const workerSession = await ext.cdp.attachWorker(worker.targetId);
      const tabs = await ext.cdp.evaluate(workerSession,`(async()=>{const initial=(await chrome.tabs.query({}))[0];await chrome.tabs.create({windowId:initial.windowId,url:${JSON.stringify(origin)}+'/tab0'});return await chrome.tabs.query({windowId:initial.windowId})})()`);
      const windows = await ext.cdp.evaluate(workerSession,'chrome.windows.getAll().then(w=>w.length)');
      const shellReport = await until(async()=>{const r=await nativeCommand(ext,'status');return r.length===1 && r[0].rows===2 ? r[0] : null;},'extension tab in Flare window');
      check(tabs.length===2 && windows===1 && shellReport.embedded,'an extension\'s new tab joins Flare\'s window');
      await ext.cdp.evaluate(workerSession,`chrome.tabs.update(${tabs[0].id},{active:true})`);
      const before = await until(async()=>{const w=await ext.cdp.evaluate(ext.page,'document.visibilityState==="visible" && innerWidth');return w||null;},'first tab active');
      const split = await ext.cdp.evaluate(workerSession,`chrome.tabs.createSplit([${tabs[0].id},${tabs[1].id}])`);
      check(await until(()=>ext.cdp.evaluate(ext.page,`innerWidth<${before}*0.65`),'split view in Flare window'),'Chrome split view lays out inside Flare\'s window');
      await ext.cdp.evaluate(workerSession,`chrome.tabs.unsplit(${split})`);
      check(await until(()=>ext.cdp.evaluate(ext.page,`innerWidth>=${before}*0.95`),'unsplit in Flare window'),'unsplitting restores the page width');
      // Exercise Flare's production typed action and native CEF join, not chrome.tabs.createSplit.
      const nativePair = await until(async()=>{const r=(await nativeCommand(ext,'status'))[0];return r?.bindings.length===2 ? r.bindings : null;},'two saved native split pages');
      const otherPage = await until(async()=>(await ext.cdp.targets()).find(t=>t.type==='page'&&t.url===origin+'/tab0'),'second native split page');
      const otherSession = await ext.cdp.attach(otherPage.targetId);
      await ext.cdp.evaluate(ext.page,'window.flareSplitIdentity="first"');
      await ext.cdp.evaluate(otherSession,'window.flareSplitIdentity="second"');
      await nativeCommand(ext,'ui '+JSON.stringify({operation:'splitPage',record:nativePair[1].record,anchor:nativePair[0].record,name:'right'}));
      check(await until(()=>ext.cdp.evaluate(ext.page,`innerWidth<${before}*0.65`),'native existing-tab split'),'Flare joins existing pages through its native split action');
      const joinedReport=(await nativeCommand(ext,'status'))[0];
      check(nativePair.every(b=>joinedReport.bindings.some(a=>a.native===b.native&&a.record===b.record)),'native split retains both browser and saved-page identities');
      check(await ext.cdp.evaluate(ext.page,'window.flareSplitIdentity')==='first' && await ext.cdp.evaluate(otherSession,'window.flareSplitIdentity')==='second','native split retains both live documents without reload');
      const unsplitHeight=await ext.cdp.evaluate(ext.page,'innerHeight');
      for (const direction of ['left','top','bottom']) {
        const splitID=await ext.cdp.evaluate(workerSession,`chrome.tabs.get(${tabs[0].id}).then(t=>t.splitViewId)`);
        await ext.cdp.evaluate(workerSession,`chrome.tabs.unsplit(${splitID})`);
        await until(()=>ext.cdp.evaluate(ext.page,`innerWidth>=${before}*0.95 && innerHeight>=${unsplitHeight}*0.95`),'full viewport before directional split');
        const fullHeight=await ext.cdp.evaluate(ext.page,'innerHeight');
        await nativeCommand(ext,'ui '+JSON.stringify({operation:'splitPage',record:nativePair[1].record,anchor:nativePair[0].record,name:direction}));
        const vertical=direction==='top'||direction==='bottom';
        check(await until(()=>ext.cdp.evaluate(ext.page,vertical?`innerHeight<${fullHeight}*0.65 && innerWidth>${before}*0.9`:`innerWidth<${before}*0.65`),'directional split '+direction),'native '+direction+' split uses the requested layout axis');
        // The shipped engine enables the nested split model by default, so pane order comes from its tree whenever it reports available.
        const order=(await nativeCommand(ext,'status'))[0].nestedSplit?.available
          ? await (async()=>{const r=(await nativeCommand(ext,'status'))[0];const leaves=r.nestedSplit.nodes.filter(n=>n.browser>0).map(n=>n.browser);return {target:leaves.indexOf(nativePair[0].native),source:leaves.indexOf(nativePair[1].native)};})()
          : await ext.cdp.evaluate(workerSession,`Promise.all([chrome.tabs.get(${tabs[0].id}),chrome.tabs.get(${tabs[1].id})]).then(([a,b])=>({target:a.index,source:b.index}))`);
        check(order.source>=0&&order.target>=0&&(order.source<order.target)===(direction==='left'||direction==='top'),'native '+direction+' split has the requested pane reading order in LTR');
        check(await ext.cdp.evaluate(ext.page,'window.flareSplitIdentity')==='first' && await ext.cdp.evaluate(otherSession,'window.flareSplitIdentity')==='second','native '+direction+' split preserves document state');
      }
      if (process.argv.includes('--nested-splits')) {
        const added=[];
        for (const [index,direction] of ['right','bottom'].entries()) {
          const url=origin+'/nested-'+index;
          const created=await ext.cdp.evaluate(workerSession,`chrome.tabs.create({windowId:${tabs[0].windowId},url:${JSON.stringify(url)}})`);
          const page=await until(async()=>(await ext.cdp.targets()).find(t=>t.type==='page'&&t.url===url),'nested page target');
          const session=await ext.cdp.attach(page.targetId);
          await ext.cdp.evaluate(session,`window.flareNestedIdentity=${index+1}`);
          const binding=await until(async()=>{const r=(await nativeCommand(ext,'status'))[0];return r.bindings.find(b=>!nativePair.some(p=>p.record===b.record)&&!added.some(p=>p.record===b.record));},'new nested saved binding');
          added.push({...binding,session,chromeID:created.id});
          await nativeCommand(ext,'ui '+JSON.stringify({operation:'splitPage',record:binding.record,anchor:nativePair[1].record,name:direction}));
          const expected=5+index*2;
          const r=await until(async()=>{const r=(await nativeCommand(ext,'status'))[0];return !r.pendingSplit&&r.nestedSplit?.status===0&&r.nestedSplit.count===expected?r:null;},'nested tree with '+(index+3)+' panes');
          check(r.nestedSplit.available&&r.nestedSplit.nodes.filter(n=>n.browser>0).length===index+3,'native nested tree owns exactly '+(index+3)+' live panes');
          check(nativePair.every(b=>r.bindings.some(a=>a.native===b.native&&a.record===b.record)),'nested insertion retains original browser and saved identities');
          check(await ext.cdp.evaluate(ext.page,'window.flareSplitIdentity')==='first'&&await ext.cdp.evaluate(otherSession,'window.flareSplitIdentity')==='second','nested insertion preserves original documents');
          for (const a of added) check(await ext.cdp.evaluate(a.session,`window.flareNestedIdentity>0&&document.visibilityState==='visible'&&innerWidth>0&&innerHeight>0`),'nested leaf remains live and visible');
        }
        if (process.argv.includes('--resize-interactive')) {
          const before=(await nativeCommand(ext,'status'))[0];
          await fs.writeFile('/tmp/flare-resize-interactive-ready.json',JSON.stringify(before));
          console.log('RESIZE_INTERACTIVE_READY');
          await until(()=>fs.access('/tmp/flare-resize-interactive-done').then(()=>true).catch(()=>false),'physical divider interaction',600000);
          const after=(await nativeCommand(ext,'status'))[0];
          await fs.writeFile('/tmp/flare-resize-interactive-after.json',JSON.stringify(after));
          check(!isDeepStrictEqual(before.nestedSplit.saved,after.nestedSplit.saved),'physical resize persists changed weights');
          check(nativePair.every(b=>after.bindings.some(a=>a.native===b.native&&a.record===b.record)),'physical resize preserves browser identities');
          check(await ext.cdp.evaluate(ext.page,'window.flareSplitIdentity')==='first'&&await ext.cdp.evaluate(otherSession,'window.flareSplitIdentity')==='second','physical resize preserves documents');
        }
        for (const a of added.toReversed()) {
          await nativeCommand(ext,'ui '+JSON.stringify({operation:'closePage',record:a.record}));
          const count=added.indexOf(a)===1?5:3;
          check(await until(async()=>{const r=(await nativeCommand(ext,'status'))[0];return !r.bindings.some(b=>b.record===a.record)&&r.nestedSplit?.count===count;},'nested close collapses branch'),'closing a nested pane collapses the native layout');
        }
      }
      await nativeCommand(ext,'ui '+JSON.stringify({operation:'unload',id:nativePair[1].native}));
      await until(async()=>{const r=(await nativeCommand(ext,'status'))[0];return r.bindings.length===1&&!r.bindings.some(b=>b.native===nativePair[1].native);},'saved source unloads before split');
      await nativeCommand(ext,'ui '+JSON.stringify({operation:'splitPage',record:nativePair[1].record,anchor:nativePair[0].record,name:'right'}));
      const reloadedSplit=await until(async()=>{const r=(await nativeCommand(ext,'status'))[0];return r.bindings.length===2&&!r.pendingSplit&&await ext.cdp.evaluate(ext.page,`innerWidth<${before}*0.65`) ? r:null;},'unloaded saved page joins native split');
      check(reloadedSplit.bindings.filter(b=>b.record===nativePair[1].record).length===1 && reloadedSplit.bindings.find(b=>b.record===nativePair[1].record).native!==nativePair[1].native,'splitting an unloaded saved page creates exactly one replacement browser');
      check(reloadedSplit.bindings.some(b=>b.native===nativePair[0].native&&b.record===nativePair[0].record)&&await ext.cdp.evaluate(ext.page,'window.flareSplitIdentity')==='first','loading a split source retains the existing target browser and document');
      // The extension's action is drawn by Flare in the page bar (patch 0004); pressing it opens the popup there.
      // One press: a second would close the popup again. The snapshot carries actions within its 2 s refresh.
      await new Promise(r=>setTimeout(r,2500));
      await nativeCommand(ext,'extension '+ext.fixtureID);
      const pressed = await until(()=>/extension action ran \S+ anchored at (-?\d+),(-?\d+) (\d+)x(\d+)/.exec(ext.text),'extension button');
      check(+pressed[3]>0 && +pressed[4]>0,'the page bar shows the extension and its button has a frame to anchor to');
      const popupTarget = await until(async()=>(await ext.cdp.targets()).find(t=>t.url===`chrome-extension://${ext.fixtureID}/popup.html`),'Flare window extension popup');
      const popupSession = await ext.cdp.attach(popupTarget.targetId);
      check(await until(()=>ext.cdp.evaluate(popupSession,`document.title==='Flare popup verified'`),'Flare window popup messaging'),'the extension popup opens from Flare\'s button and talks to its background worker');
      const where = await ext.cdp.evaluate(popupSession,'({x:screenX,y:screenY})');
      check(Math.abs(where.y-(+pressed[2]+ +pressed[4]))<=40 && where.x<=+pressed[1]+ +pressed[3]+20,`the popup hangs below Flare's button (popup ${where.x},${where.y}; button ${pressed[1]},${pressed[2]} ${pressed[3]}x${pressed[4]})`);
      // The command bar lists the extension's action by name and choosing it runs the action, as the
      // page bar button does (the second run toggles the popup the first opened). Manifest commands are not exposed by the engine.
      const runs = ()=>(ext.text.match(/extension action ran /g)||[]).length;
      const runsBefore = runs();
      await nativeCommand(ext,'command-bar 1 Open Flare Smoke');
      check(/command bar results: [^\n]*Open Flare Smoke/.test(ext.text),'the command bar lists an installed extension\'s action by name');
      check(await until(()=>runs()===runsBefore+1,'command bar runs the extension action'),'choosing the extension in the command bar runs its action through the engine');
      // Picture in Picture from the extra tab (a tab Flare's window gained after its first page).
      const extraTarget = await until(async()=>(await ext.cdp.targets()).find(t=>t.type==='page'&&t.url===origin+'/tab0'),'extra tab target');
      const extra = await ext.cdp.attach(extraTarget.targetId);
      await nativeCommand(ext,'ui '+JSON.stringify({operation:'selectPage',record:nativePair[1].record}));
      const pip = await ext.cdp.evaluate(extra,`(async()=>{const c=document.createElement('canvas');c.width=64;c.height=64;const g=c.getContext('2d');const t=setInterval(()=>{g.fillStyle='#'+Math.floor(Math.random()*4096).toString(16).padStart(3,'0');g.fillRect(0,0,64,64);},50);const v=document.createElement('video');v.muted=true;v.srcObject=c.captureStream(20);document.body.append(v);await v.play();const w=await v.requestPictureInPicture();const ok=document.pictureInPictureElement===v&&w.width>0;await document.exitPictureInPicture();clearInterval(t);return ok;})().catch(e=>String(e))`);
      check(pip===true,`a video in an extra tab of Flare's window opens and leaves Picture in Picture (${pip})`);
      await nativeCommand(ext,'ui '+JSON.stringify({operation:'command',command:'IDC_DEV_TOOLS'}));
      check(await until(async()=>(await ext.cdp.targets()).some(t=>t.url.startsWith('devtools://')),'DevTools in Flare window'),'DevTools opens for a page in Flare\'s window');
      await stop(ext);
      {
        // A page of another Space joins a native split in Flare's window. It is found in the command bar
        // and chosen through the typed action the command bar's result sends.
        const cross = await start(path.join(root,'cross-space-profile'),false);
        try {
          const status = async()=>(await nativeCommand(cross,'status'))[0];
          const first = await until(async()=>{const r=await status();return r?.bindings.length===1 && r.layoutWindow ? r : null;},'cross-Space fixture window');
          const w = first.layoutWindow, home = first.workspace, here = first.bindings[0].record;
          const width = await until(async()=>{const v=await cross.cdp.evaluate(cross.page,'document.visibilityState==="visible" && innerWidth');return v||null;},'first page shown');
          await cross.cdp.evaluate(cross.page,'window.flareCrossIdentity="here";true');
          await nativeCommand(cross,'ui '+JSON.stringify({operation:'createWorkspace',name:'Elsewhere'}));
          const elsewhere = (await until(async()=>{const r=await status();return r.workspace!==home && r.bindings.length===2 ? r : null;},'second Space')).workspace;
          const far = (await layoutCommand(cross,'createTab',w,{url:origin+'/cross-space-far',title:'Far page',select:false,target:elsewhere})).id;
          const other = (await layoutCommand(cross,'createTab',w,{url:origin+'/cross-space-other',title:'Other profile page',select:false,target:elsewhere})).id;
          await nativeCommand(cross,'ui '+JSON.stringify({operation:'selectWorkspace',workspace:home}));
          await until(async()=>{const r=await status();return r.workspace===home && r.selectedPage===here;},'back in the first Space');
          await nativeCommand(cross,'command-bar 0 split far');
          check(await until(()=>/command bar results: [^\n]*Split right: Far page/.test(cross.text),'command bar lists the far page'),'the command bar lists a page of the other Space as a split when the text says split');
          await nativeCommand(cross,'ui '+JSON.stringify({operation:'splitFromSpace',record:far,name:'right'}));
          const joined = await until(async()=>{const r=await status();return !r.pendingSplit && r.bindings.some(b=>b.record===far) && await cross.cdp.evaluate(cross.page,`innerWidth<${width}*0.65`) ? r : null;},'cross-Space page joins a native split',40000);
          const saved = await layoutCommand(cross,'snapshot',w);
          check(saved.layout.workspaces.find(s=>s.id===home).tabs.some(t=>t.id===far) && !saved.layout.workspaces.find(s=>s.id===elsewhere).tabs.some(t=>t.id===far),'the page moved into this Space, keeping its identity');
          // Only the nested-split engine saves a native split (for any two pages); the commit follows the native join.
          if (joined.nestedSplit?.available) {
            const group = await until(async()=>(await layoutCommand(cross,'snapshot',w)).splits.groups.find(g=>JSON.stringify(g.root).includes(far)),'saved cross-Space split');
            check(group.workspaceID===home && JSON.stringify(group.root).includes(here),'the saved split belongs to this Space and holds both pages');
          } else console.log('NOTE this engine does not save native splits, so no saved group was checked for the cross-Space split');
          check(joined.bindings.filter(b=>b.record===far).length===1 && joined.bindings.some(b=>b.record===here && b.native===first.bindings[0].native) && await cross.cdp.evaluate(cross.page,'window.flareCrossIdentity')==='here','one browser was made for it and the page already here was not reloaded');
          check(await until(async()=>(await cross.cdp.targets()).some(t=>t.type==='page'&&t.url===origin+'/cross-space-far'),'far page loaded') && (await nativeCommand(cross,'status')).length===1,'its address is loaded beside the first page, in the same window');
          // Another profile's Space: refused at the sidebar and by the layout owner; nothing moves.
          const profile = (await layoutCommand(cross,'createProfile',w,{name:'Apart'})).id;
          await layoutCommand(cross,'assignProfile',w,{id:elsewhere,profile});
          await nativeCommand(cross,'ui '+JSON.stringify({operation:'selectWorkspace',workspace:home}));
          await until(async()=>(await layoutCommand(cross,'snapshot',w,{sidebar:true})).sidebar.spaces.find(s=>s.id===elsewhere)?.profile===profile,'assignment published');
          await delay(500);
          const refusedBefore = cross.text.split('Flare: sidebar action was refused').length;
          await nativeCommand(cross,'ui '+JSON.stringify({operation:'splitFromSpace',record:other,name:'bottom'}));
          check(await until(()=>cross.text.split('Flare: sidebar action was refused').length>refusedBefore,'cross-profile refused'),'a page of another profile\'s Space is refused');
          cross.child.stdin.write('layout '+JSON.stringify({operation:'adoptForSplit',window:w,id:other,target:here})+'\n');
          const denied = await until(()=>cross.layoutReports.shift(),'cross-profile adopt');
          const still = await layoutCommand(cross,'snapshot',w);
          check(denied.ok===false && denied.error.code==='profile' && still.layout.workspaces.find(s=>s.id===elsewhere).tabs.some(t=>t.id===other) && (await status()).bindings.every(b=>b.record!==other),'the layout owner refuses it by profile; the page stays in its Space and no browser is made');
        } finally { await stop(cross); }
      }
      if (process.argv.includes('--nested-splits')) {
        const profile=path.join(root,'nested-restore-profile');
        let restored=await start(profile,false);
        const initial=await until(async()=>{const r=(await nativeCommand(restored,'status'))[0];return r?.bindings.length===1?r:null;},'nested restore fixture window');
        const records=[initial.bindings[0].record];
        for (const [i,direction] of ['right','bottom'].entries()) {
          const created=await layoutCommand(restored,'createTab',initial.layoutWindow,{url:origin+'/restore-pane-'+i,title:'Restore pane '+i,select:false});
          records.push(created.id);
          await nativeCommand(restored,'ui '+JSON.stringify({operation:'splitPage',record:created.id,anchor:records[i],name:direction}));
          await until(async()=>{const r=(await nativeCommand(restored,'status'))[0];return !r.pendingSplit&&r.nestedSplit?.count===3+i*2;},'saved nested restore fixture');
        }
        const saved=(await nativeCommand(restored,'status'))[0].nestedSplit.saved;
        check(saved?.groups.length===1,'native nested layout persists one canonical saved group');
        await stop(restored);
        restored=await start(profile,false,true,true);
        const reopened=await until(async()=>{const r=(await nativeCommand(restored,'status'))[0];return r?.nestedSplit?.count===5&&!r.pendingSplit?r:null;},'nested saved group restored after restart');
        check(records.every(id=>reopened.bindings.filter(b=>b.record===id).length===1),'restart restores each saved pane exactly once');
        check(isDeepStrictEqual(reopened.nestedSplit.saved,saved),'restart retains saved branch and page identities');
        const pages=(await restored.cdp.targets()).filter(t=>t.type==='page'&&t.url.startsWith(origin));
        check(pages.length===3,'restart recreates three page targets for the saved tree');
        for (const page of pages) {
          const session=await restored.cdp.attach(page.targetId);
          check(await restored.cdp.evaluate(session,`document.visibilityState==='visible'&&innerWidth>0&&innerHeight>0`),'restored nested page is visible');
        }
        await nativeCommand(restored,'ui '+JSON.stringify({operation:'separateSplit',record:records[0]}));
        check(await until(async()=>{const r=(await nativeCommand(restored,'status'))[0];return r.nestedSplit?.count===0&&r.bindings.length===3&&r.nestedSplit.saved?.groups.length===0;},'separate restored split'),'Separate keeps pages and clears both native and saved split ownership');
        await stop(restored);
      }
      if (crossGroupSplits) await crossGroupCase();
    }
    {
      // A fresh runtime of its own, so no earlier window or profile is in the way.
      const autofillApp = await start(path.join(root,'autofill-profile'),false);
      await until(async()=>{const r=await nativeCommand(autofillApp,'status');return r.length===1 && r[0].layoutWindow ? r : null;},'autofill native window');
      await autofillCase(autofillApp,{profiles:true});
      await stop(autofillApp);
    }
    if (process.argv.includes('--patched-cef')) await extensionCommandsCase();
    console.log(`OK: ${checks} Chromium Views host runtime checks`);
  } else if (archiveOnly) {
    const profile = path.join(root,'archive-profile');
    let app = await start(profile,false);
    let report = await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r?.bindings.length===1 ? r:null;},'initial archived-page binding');
    const window = report.layoutWindow, home = report.workspace, original = report.bindings[0];
    const savedURL = origin+'/saved?restore=1#section';
    await app.cdp.send('Page.navigate',{url:savedURL},app.page);
    await until(async()=>(await layoutCommand(app,'pageInfo',window,{id:original.record})).page?.url===savedURL,'closed address metadata reaches Flare');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'createWorkspace',name:'Reopen origin check'}));
    report = await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r.workspace!==home && r.bindings.length===2 ? r:null;},'second Space keeper');
    const other = report.workspace, keeper = report.bindings.find(b=>b.native!==original.native);
    await nativeCommand(app,'focus '+original.native);
    await nativeCommand(app,'close-current');
    await until(async()=>!(await nativeCommand(app,'status'))[0].ids.includes(original.native),'original native browser closes');
    check((await layoutCommand(app,'snapshot',window)).layout.archive.some(a=>a.id===original.record),'a confirmed close places the exact record in Flare archive');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'selectWorkspace',workspace:other}));
    await nativeCommand(app,'reopen-closed');
    report = await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r.workspace===home && r.selectedPage===original.record && r.bindings.some(b=>b.record===original.record) ? r:null;},'menu restores original page and Space');
    const restored = report.bindings.find(b=>b.record===original.record);
    check(restored.native!==original.native,'reopen binds a new native browser to the original saved identity');
    check(report.bindings.filter(b=>b.record===original.record).length===1 && report.bindings.some(b=>b.native===keeper.native),'reopen creates one view and keeps the other Space live');
    const restoredLayout = (await layoutCommand(app,'snapshot',window)).layout;
    check(!restoredLayout.archive.some(a=>a.id===original.record),'successful reopen consumes the archive entry once');
    check(restoredLayout.workspaces.find(w=>w.id===home).tabs.filter(t=>t.id===original.record).length===1,'reopen does not register a duplicate Flare page');
    await until(async()=>(await app.cdp.targets()).some(t=>t.type==='page'&&t.url===savedURL),'restored URL retains query and fragment');
    check(true,'the restored native page loads its saved query and fragment');
    const beforeEmpty = report.ids.length;
    await nativeCommand(app,'reopen-closed');
    check((await nativeCommand(app,'status'))[0].ids.length===beforeEmpty,'an empty Flare archive does not fall back to Chromium duplicate restore');
    await nativeCommand(app,'focus '+restored.native); await nativeCommand(app,'close-current');
    await until(async()=>!(await nativeCommand(app,'status'))[0].ids.includes(restored.native),'restored page closes again');
    // The Archive panel lists the shared archive and restores through the panel's native callback.
    await nativeCommand(app,'ui '+JSON.stringify({operation:'showArchive'}));
    check(await until(()=>app.text.includes('archive window opened'),'archive panel opens'),'the Archive panel opens from the sidebar');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'selectWorkspace',workspace:other}));
    await nativeCommand(app,'archive-restore '+original.record);
    report = await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r.workspace===home && r.selectedPage===original.record && r.bindings.some(b=>b.record===original.record) ? r:null;},'archive panel restores page and Space');
    check(report.bindings.filter(b=>b.record===original.record).length===1,'an Archive panel restore binds one live page to the original identity in its Space');
    check(!(await layoutCommand(app,'snapshot',window)).layout.archive.some(a=>a.id===original.record),'an Archive panel restore consumes the entry');
    await nativeCommand(app,'archive-restore '+original.record);
    check((await nativeCommand(app,'status'))[0].bindings.filter(b=>b.record===original.record).length===1,'restoring a record that is no longer archived creates nothing');
    const panelRestored = report.bindings.find(b=>b.record===original.record);
    await nativeCommand(app,'focus '+panelRestored.native); await nativeCommand(app,'close-current');
    await until(async()=>!(await nativeCommand(app,'status'))[0].ids.includes(panelRestored.native),'panel-restored page closes');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'selectWorkspace',workspace:other}));
    await stop(app);
    // The second Space was selected before quitting, so no page of the fixture origin is restored.
    app = await start(profile,false,true,true);
    await until(async()=>(await nativeCommand(app,'status'))[0]?.layoutWindow===window,'original layout window restored');
    await nativeCommand(app,'reopen-closed');
    report = await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r.selectedPage===original.record && r.workspace===home ? r:null;},'archive restore after restart');
    check(report.bindings.filter(b=>b.record===original.record).length===1,'Reopen Closed Tab works after restart without Chrome restore-history ownership');
    await stop(app);
    console.log(`OK: ${checks} Chromium archive runtime checks`);
  } else if (closeOnly) {
    const profile = path.join(root,'close-profile');
    const app = await start(profile,false);
    const initial = await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r?.bindings.length===1 ? r : null;},'native page record');
    const record = initial.bindings[0].record, nativeID = initial.bindings[0].native, window = initial.layoutWindow;
    const keeper = await app.cdp.send('Target.createTarget',{url:origin+'/keeper',background:true});
    await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r?.ids.length===2;},'keeper page registered');
    const beforeThird = (await nativeCommand(app,'status'))[0].ids;
    await app.cdp.send('Target.createTarget',{url:origin+'/nonfirst',background:true});
    const withThird = await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r?.bindings.length===3 ? r : null;},'nonfirst native page');
    const third = withThird.bindings.find(b=>!beforeThird.includes(b.native));
    await nativeCommand(app,'focus '+third.native);
    await nativeCommand(app,'close-current');
    await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r?.ids.length===2 && !r.ids.includes(third.native);},'active nonfirst tab closes');
    const nonfirstLayout = (await layoutCommand(app,'snapshot',window)).layout;
    check(nonfirstLayout.archive.some(p=>p.id===third.record),'Close archives the active page when it is not the first native browser');
    check(nonfirstLayout.workspaces.some(w=>w.tabs.some(t=>t.id===record)),'Close of another tab preserves the first page record');
    await nativeCommand(app,'focus '+nativeID);
    await nativeCommand(app,'close-current');
    await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r?.ids.length===1 && !r.ids.includes(nativeID);},'menu closes requested native page');
    check(true,'native Close command closes the active Chromium page');
    const snapshot = await layoutCommand(app,'snapshot',window);
    check(snapshot.layout.archive.some(p=>p.id===record),'native Close command archives the matching Flare page record');
    check(!snapshot.layout.workspaces.some(w=>w.tabs.some(t=>t.id===record)),'native Close command removes the closed regular page from its Space');
    const keeperReport = (await nativeCommand(app,'status'))[0];
    const keeperNative = keeperReport.bindings[0].native, keeperRecord = keeperReport.bindings[0].record;
    await app.cdp.send('Target.createTarget',{url:origin+'/observer',background:true});
    await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r?.ids.length===2;},'observer page registered');
    const keeperSession = await app.cdp.attach(keeper.targetId);
    await app.cdp.send('Page.enable',{},keeperSession);
    await nativeCommand(app,'focus '+keeperNative);
    await app.cdp.send('Input.dispatchMouseEvent',{type:'mousePressed',x:20,y:20,button:'left',clickCount:1},keeperSession);
    await app.cdp.send('Input.dispatchMouseEvent',{type:'mouseReleased',x:20,y:20,button:'left',clickCount:1},keeperSession);
    await app.cdp.evaluate(keeperSession,"window.onbeforeunload=e=>{e.preventDefault();e.returnValue='';};true");
    await nativeCommand(app,'close-current');
    const dialog = await until(()=>app.cdp.dialogEvents.find(e=>e.method==='Page.javascriptDialogOpening'&&e.sessionId===keeperSession),'beforeunload dialog');
    check(dialog.params.type==='beforeunload','native Close waits for the real page beforeunload dialog');
    await nativeCommand(app,'dialog stay '+keeperNative);
    await until(()=>app.cdp.dialogEvents.find(e=>e.method==='Page.javascriptDialogClosed'&&e.sessionId===keeperSession),'canceled dialog completes');
    const canceled = (await nativeCommand(app,'status'))[0];
    check(canceled.ids.includes(keeperNative),'canceling beforeunload keeps the same native page alive');
    const canceledLayout = await layoutCommand(app,'snapshot',window);
    check(canceledLayout.layout.workspaces.some(w=>w.tabs.some(t=>t.id===keeperRecord))&&!canceledLayout.layout.archive.some(p=>p.id===keeperRecord),'canceled Close leaves the shared record unarchived');
    app.cdp.dialogEvents.length=0;
    await nativeCommand(app,'close-current');
    await until(()=>app.cdp.dialogEvents.some(e=>e.method==='Page.javascriptDialogOpening'&&e.sessionId===keeperSession),'retry close dialog');
    await nativeCommand(app,'dialog leave '+keeperNative);
    await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r?.ids.length===1 && !r.ids.includes(keeperNative);},'accepted retry closes the exact page');
    const accepted = await layoutCommand(app,'snapshot',window);
    check(accepted.layout.archive.some(p=>p.id===keeperRecord),'accepting a retry archives the page only after native close completion');
    const observerReport = (await nativeCommand(app,'status'))[0];
    const observerNative = observerReport.bindings[0].native, observerRecord = observerReport.bindings[0].record;
    await nativeCommand(app,'ui '+JSON.stringify({operation:'favoritePage',record:observerRecord}));
    await app.cdp.send('Target.createTarget',{url:origin+'/remaining',background:true});
    const withRemaining = await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r?.bindings.length===2 ? r : null;},'remaining page registered');
    const remaining = withRemaining.bindings.find(b=>b.native!==observerNative);
    await nativeCommand(app,'focus '+observerNative);
    await nativeCommand(app,'close-current');
    await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r?.ids.length===1 && !r.ids.includes(observerNative);},'favorite native view unloads');
    check((await layoutCommand(app,'pageInfo',window,{id:observerRecord})).page.kind==='favorite','native Close unloads a favorite without deleting its saved record');
    await app.cdp.send('Target.createTarget',{url:origin+'/separate-window',newWindow:true});
    await until(async()=>(await nativeCommand(app,'status')).length===2,'separate normal window');
    await nativeCommand(app,'focus '+remaining.native);
    await nativeCommand(app,'close-window');
    await until(async()=>{const r=await nativeCommand(app,'status');return r.length===1 && r[0].layoutWindow!==window;},'native window close');
    const preserved = (await layoutCommand(app,'openWindow',window)).layout;
    check(preserved.workspaces.some(w=>w.tabs.some(t=>t.id===remaining.record))&&!preserved.archive.some(p=>p.id===remaining.record),'closing a window preserves its regular saved pages');
    check(preserved.workspaces.some(w=>w.favorites?.some(t=>t.id===observerRecord)),'window closure retains unloaded saved-site tiles');
    await stop(app);

    const last = await start(path.join(root,'last-tab-profile'),false);
    const only = await until(async()=>{const r=(await nativeCommand(last,'status'))[0];return r?.bindings.length===1 ? r : null;},'last-tab record');
    await last.cdp.send('Page.enable',{},last.page);
    await nativeCommand(last,'focus '+only.ids[0]);
    await last.cdp.evaluate(last.page,"window.onbeforeunload=e=>{e.preventDefault();e.returnValue='';};true");
    await nativeCommand(last,'close-current');
    await until(()=>last.cdp.dialogEvents.some(e=>e.method==='Page.javascriptDialogOpening'),'last-tab dialog');
    await nativeCommand(last,'dialog stay '+only.ids[0]);
    await until(()=>last.cdp.dialogEvents.some(e=>e.method==='Page.javascriptDialogClosed'),'last-tab cancellation');
    check((await nativeCommand(last,'status'))[0]?.ids.includes(only.ids[0]),'canceling the last tab keeps the application and page alive');
    await last.cdp.send('Target.createTarget',{url:origin+'/quit-child',background:true});
    const quitViews = await until(async()=>{const r=(await nativeCommand(last,'status'))[0];return r?.bindings.length===2 ? r : null;},'quit child registered');
    const quitChild = quitViews.bindings.find(b=>b.native!==only.ids[0]);
    last.cdp.dialogEvents.length=0;
    last.child.stdin.write('quit\n');
    await until(()=>last.cdp.dialogEvents.some(e=>e.method==='Page.javascriptDialogOpening'),'quit beforeunload sheet');
    await nativeCommand(last,'dialog stay '+only.ids[0]);
    await until(()=>last.cdp.dialogEvents.some(e=>e.method==='Page.javascriptDialogClosed'),'quit cancellation completes');
    const afterQuit = await until(async()=>{const r=(await nativeCommand(last,'status'))[0];return r?.ids.length===1 && r.ids.includes(only.ids[0]) ? r : null;},'mixed quit child outcomes');
    check(afterQuit.bindings[0].record===only.bindings[0].record,'canceled Quit retains the exact surviving page after other pages close');
    const quitLayout = (await layoutCommand(last,'snapshot',only.layoutWindow)).layout;
    check(quitLayout.workspaces.some(w=>w.tabs.some(t=>t.id===quitChild.record))&&!quitLayout.archive.some(p=>p.id===quitChild.record),'Quit preserves records for pages that closed before another page canceled');
    await last.cdp.evaluate(last.page,'window.onbeforeunload=null;true');
    await stop(last);
    console.log(`OK: ${checks} Chromium close runtime checks`);
  } else if (workspaceOnly) {
    const profile = path.join(root,'workspace-profile');
    let app = await start(profile,false);
    let report = await until(async()=>{const r=await nativeCommand(app,'status');return r.length===1 && r[0].bindings.length===1 ? r[0] : null;},'live page registered with Flare');
    const window = report.layoutWindow, home = report.workspace, first = report.bindings[0].record;
    const firstNative = report.bindings[0].native;
    check(!!window && !!first,'normal native window owns a stable Flare page record');
    await app.cdp.evaluate(app.page,'window.flareSpaceMarker="preserved";true');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'favoritePage',record:first}));
    let snapshot = await layoutCommand(app,'snapshot',window);
    check(snapshot.layout.workspaces.find(w=>w.id===home).favorites[0].id===first,'SwiftUI Favorite action uses the shared Space owner');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'createWorkspace',name:'Projects'}));
    report = await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r.workspace!==home && r.bindings.length===2 ? r : null;},'new Space native tab');
    const projects = report.workspace;
    snapshot = await layoutCommand(app,'snapshot',window);
    check(snapshot.layout.workspaces.find(w=>w.id===projects).favorites===undefined || snapshot.layout.workspaces.find(w=>w.id===projects).favorites.length===0,'new Space has its own saved-site tiles');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'selectWorkspace',workspace:home}));
    report = await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r.workspace===home && r.selectedPage===first && r.selected===firstNative ? r : null;},'return to original live page');
    check(await app.cdp.evaluate(app.page,'window.flareSpaceMarker')==='preserved','switching Spaces reuses the existing Chromium page without reloading');
    const swipe = (phase,dx=0,dy=0)=>nativeCommand(app,'ui-swipe '+JSON.stringify({phase,dx,dy}));
    await swipe(0); await swipe(1,-120,0);
    let duringSwipe = (await nativeCommand(app,'status'))[0];
    check(duringSwipe.workspace===home && duringSwipe.ids.length===report.ids.length,'swipe preview creates no pages and does not commit selection');
    await swipe(3);
    check((await nativeCommand(app,'status'))[0].workspace===home,'canceling a swipe keeps its original Space');
    await swipe(0); await swipe(1,-120,0); await swipe(2);
    await until(async()=>(await nativeCommand(app,'status'))[0].workspace===projects,'gesture owner commits next Space');
    check((await layoutCommand(app,'snapshot',window)).layout.selectedWorkspaceID===projects,'swipe commit reaches the persistent window selection');
    await swipe(0); await swipe(1,120,0); await swipe(2);
    report = await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r.workspace===home && r.selected===firstNative ? r:null;},'swipe returns to original native page');
    check(await app.cdp.evaluate(app.page,'window.flareSpaceMarker')==='preserved','swiping between Spaces preserves live page state');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'setWorkspaceGlyph',workspace:home,glyph:'bolt'}));
    const glyphSpace = (await layoutCommand(app,'snapshot',window)).layout.workspaces.find(w=>w.id===home);
    check(glyphSpace.glyph==='bolt','native icon menu dispatcher saves the Space glyph');
    const customTheme = {primary:'#72626B',secondary:'#8B7A72',intensity:0.35,finish:'solid',angle:45};
    const themed = await layoutCommand(app,'setWorkspaceTheme',window,{id:home,theme:customTheme});
    check(themed.ok && themed.layout.workspaces.find(w=>w.id===home).theme.primary==='#72626B','shared theme mutation saves through the original theme model');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'editWorkspaceTheme',workspace:home}));
    check(await app.cdp.evaluate(app.page,'window.flareSpaceMarker')==='preserved','opening the reused theme designer retains live Chromium page state');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'unfavoritePage',record:first}));
    await nativeCommand(app,'ui '+JSON.stringify({operation:'pinPage',record:first}));
    check((await layoutCommand(app,'pageInfo',window,{id:first})).page.kind==='pinned','SwiftUI un-favorite and pin retain the page identity');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'renameWorkspace',workspace:home,name:'Personal'}));
    snapshot = await layoutCommand(app,'snapshot',window);
    check(snapshot.layout.workspaces.find(w=>w.id===home).name==='Personal','SwiftUI rename publishes through the existing domain model');
    await nativeCommand(app,'ui-snapshot '+path.join(project,'build/chromium/workspace-sidebar.png'));
    const unloaded = (await layoutCommand(app,'createTab',window,{url:origin+'/saved',title:'Saved fixture',select:false})).id;
    // Refresh the typed UI from the domain before invoking a stored placeholder.
    await nativeCommand(app,'ui '+JSON.stringify({operation:'selectWorkspace',workspace:home}));
    await nativeCommand(app,'ui '+JSON.stringify({operation:'selectPage',record:unloaded}));
    report = await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r.bindings.some(b=>b.record===unloaded) && r.selectedPage===unloaded ? r : null;},'stored page loaded in its expected native window');
    check(report.bindings.filter(b=>b.record===unloaded).length===1,'an unloaded saved page creates exactly one identified native page');
    await until(async()=>(await app.cdp.targets()).some(t=>t.type==='page' && t.url===origin+'/saved'),'saved address loaded');
    check(report.ids.includes(report.bindings.find(b=>b.record===unloaded).native),'saved page binding belongs to the expected native window');
    for (let n=0;n<4;n++) {
      const destination = n%2 ? home : projects;
      await nativeCommand(app,'ui '+JSON.stringify({operation:'selectWorkspace',workspace:destination}));
      const before = (await nativeCommand(app,'status'))[0].ids;
      await nativeCommand(app,'ui '+JSON.stringify({operation:'new'}));
      const created = await until(async()=>{
        const r=(await nativeCommand(app,'status'))[0];
        const bindings=r.bindings.filter(b=>!before.includes(b.native));
        return r.workspace===destination && bindings.length===1 && r.selectedPage===bindings[0].record ? {report:r,binding:bindings[0]} : null;
      },'New Tab intent retains its requested Space');
      const owner = (await layoutCommand(app,'pageInfo',window,{id:created.binding.record})).page.workspace;
      check(owner===destination,'New Tab retains the requested Space through native window attachment '+n);
    }
    await nativeCommand(app,'ui '+JSON.stringify({operation:'selectWorkspace',workspace:home}));
    const order = async()=>(await layoutCommand(app,'snapshot',window)).layout.workspaces.find(w=>w.id===home).tabs.map(t=>t.id);
    const initialOrder = await order();
    if (initialOrder.length>=2) {
      const last = initialOrder.at(-1);
      await nativeCommand(app,'ui '+JSON.stringify({operation:'reorderPage',record:last,anchor:initialOrder[0]}));
      const moved = await until(async()=>{const o=await order();return o[0]===last ? o : null;},'reordered tab');
      check(moved.length===initialOrder.length && moved.slice(1).join()===initialOrder.slice(0,-1).join(),'sidebar reorder places the tab before its target and keeps the rest in order');
      await nativeCommand(app,'ui '+JSON.stringify({operation:'reorderPage',record:last}));
      check((await until(async()=>{const o=await order();return o.at(-1)===last ? o : null;},'tab moved to end')).join()===initialOrder.join(),'reorder without a target moves the tab last');
      const before = await order();
      const refusals = ()=>app.text.split('Flare: sidebar action was refused').length;
      const refusedBefore = refusals();
      await nativeCommand(app,'ui '+JSON.stringify({operation:'reorderPage',record:last,anchor:projects}));
      check(refusals()>refusedBefore && (await order()).join()===before.join(),'a reorder onto something other than an open tab in this Space is refused');
    }
    for (const url of ['http://a.test/1','http://b.test/1','http://a.test/2'])
      await layoutCommand(app,'createTab',window,{url,title:url,select:false});
    const untidy = await order();
    await nativeCommand(app,'ui '+JSON.stringify({operation:'tidyTabs',workspace:home}));
    const tidied = await until(async()=>{const o=await order();return o.join()!==untidy.join() ? o : null;},'tidied tabs');
    const hosts = (await layoutCommand(app,'snapshot',window)).layout.workspaces.find(w=>w.id===home).tabs.map(t=>t.url ? new URL(t.url).host : '');
    check(tidied.length===untidy.length && hosts.every((h,i)=>hosts.indexOf(h)===i || hosts[i-1]===h),'Tidy Tabs groups the Space tabs by website without adding or removing any');
    check((await layoutCommand(app,'snapshot',window,{sidebar:true})).sidebar.canUndoTidy,'the sidebar offers Undo after tidying');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'undoTidy',workspace:home}));
    check((await until(async()=>{const o=await order();return o.join()===untidy.join() ? o : null;},'undone tidy')).length===untidy.length,'Undo restores the order from before tidying');
    {
      const pinnedID = (await layoutCommand(app,'createTab',window,{url:origin+'/reset-saved',title:'Reset saved',select:false})).id;
      await layoutCommand(app,'pin',window,{id:pinnedID,url:origin+'/reset-saved'});
      const resets = (await layoutCommand(app,'resetPinnedTab',window,{id:pinnedID})).resets;
      check(resets?.length===1 && resets[0].id===pinnedID && resets[0].url===origin+'/reset-saved','resetPinnedTab names the saved address of a pinned tab');
      check((await layoutCommand(app,'resetSpacePinned',window,{id:home})).resets.some(r=>r.id===pinnedID),'resetSpacePinned includes every pinned tab of the Space');
      await nativeCommand(app,'ui '+JSON.stringify({operation:'resetSpacePinned',workspace:home}));
    }
    {
      // Toolbar visibility and the app icon choice.
      const visible = async()=>(await layoutCommand(app,'snapshot',window,{sidebar:true})).sidebar.toolbarVisible;
      const initialVisible = await visible();
      await nativeCommand(app,'ui '+JSON.stringify({operation:'toggleToolbar'}));
      check(await until(async()=>(await visible())===!initialVisible,'toolbar toggled'),'the toggleToolbar action flips the persisted toolbar setting');
      await nativeCommand(app,'ui '+JSON.stringify({operation:'toggleToolbar'}));
      check(await until(async()=>(await visible())===initialVisible,'toolbar restored'),'toggling again restores the toolbar setting');
      check((await layoutCommand(app,'setAppIcon',window,{name:'ocean'})).appIcon==='ocean' && (await layoutCommand(app,'appIcon',window)).appIcon==='ocean','the app icon choice is saved');
      await layoutCommand(app,'setAppIcon',window,{name:'sunrise'});
    }
    {
      // Suggestions come from the caller here (the suite never reaches the network).
      const ask = fields=>layoutCommand(app,'palette',window,fields);
      const typed = await ask({name:'swi'});
      check(typeof typed.suggestionURL==='string' && typed.suggestionURL.startsWith('https://') && typed.suggestionURL.includes('swi'),'the layout names a suggestion address for typed text');
      check(!(await ask({name:'swi',isPrivate:true})).suggestionURL,'a private window is given no suggestion address');
      check(!(await ask({name:'example.com'})).suggestionURL,'a typed address is not offered to the search engine');
      check((await ask({name:'swi',suggestions:['swiftui']})).palette.some(p=>p.title==='swiftui'&&p.kind==='suggestion'),'fetched suggestions appear as command bar results');
      check(!(await ask({name:'swi',suggestions:['swiftui'],isPrivate:true})).palette.some(p=>p.title==='swiftui'),'suggestions are dropped for a private window');
      {
        const results = (await ask({name:'swi',suggestions:['swiftui','swift']})).palette, firstWeb = results.findIndex(p=>p.kind==='suggestion');
        check(firstWeb>=0 && results.slice(firstWeb).every(p=>p.kind==='suggestion'),'web suggestions come after every local result');
        const splits = (await ask({name:'split'})).palette.filter(p=>p.step.operation==='splitPage');
        check(splits.every(p=>p.step.anchor && p.step.record && p.step.record!==p.step.anchor && ['right','left','top','bottom'].includes(p.step.name)),'same-Space split rows name the page, the selected page and a direction');
      }
    }
    {
      // The address is read from the layout; the suite does not open the real document services.
      const documentAddress = fields=>layoutCommand(app,'newDocument',window,fields).then(r=>r.address);
      const chosen = (await layoutCommand(app,'documentApp',window)).documentApp;
      check(chosen==='googleDocs' && await documentAddress()==='https://docs.new','New Document defaults to Google Docs');
      check((await layoutCommand(app,'palette',window,{name:'new document'})).palette.some(p=>p.title==='New Document'&&p.step.operation==='newDocument'),'the command bar offers New Document');
      await layoutCommand(app,'setDocumentApp',window,{name:'notion'});
      check(await documentAddress()==='https://notion.new' && await documentAddress({isPrivate:true})==='https://notion.new','the chosen document app sets the New Document address');
      await layoutCommand(app,'setDocumentApp',window,{name:chosen});
    }
    {
      // The addresses are read from the layout; selecting these pages would reach DuckDuckGo, so the suite does not.
      const single = await layoutCommand(app,'instantLinks',window,{name:'swift concurrency'});
      const url = new URL(single.address);
      check(url.hostname==='duckduckgo.com' && url.searchParams.get('q')==='\\swift concurrency','one search yields the top-result redirect address');
      const made = await layoutCommand(app,'instantLinks',window,{name:'alpha; beta'});
      const info = await layoutCommand(app,'pageInfo',window,{id:made.opened});
      check(info.page.kind==='pinned' && info.page.url.startsWith('https://duckduckgo.com/') && made.feedback==='Created a folder with 2 Instant Links','several searches make a pinned folder and name its first page');
      check(Array.isArray(made.openedAll)&&made.openedAll.length===2&&made.openedAll[0]===made.opened,'the reply names every folder page, first page first, for the shell to open as tabs');
    }
    {
      // The menu bar's own key equivalents. Mask bits: 1<<17 Shift, 1<<20 Command, 1<<19 Option.
      const menuKey = async title=>{app.child.stdin.write('menu-key '+title+'\n');return until(()=>app.menuReports.shift(),'menu key '+title);};
      const shift=1<<17, command=1<<20, option=1<<19;
      const toolbar = await menuKey('Hide Toolbar');
      check(toolbar.found && toolbar.key==='b' && toolbar.mask===(command|shift),'Hide Toolbar is in the View menu with the WebKit app\'s shortcut');
      const newDoc = await menuKey('New Document');
      check(newDoc.found && newDoc.key==='','New Document is in the File menu without a shortcut');
      const none = {key:'',command:false,shift:false,option:false,control:false};
      const changed = await layoutCommand(app,'setShortcuts',window,{shortcuts:{'toggleToolbar:':{key:'y',command:true,shift:false,option:true,control:false},IDC_NEW_TAB:none,IDC_RELOAD:{key:'x',command:false,shift:false,option:false,control:false}}});
      check(Object.keys(changed.shortcuts).sort().join()==='IDC_NEW_TAB,toggleToolbar:','a shortcut that would replace typing is not kept');
      check(await until(async()=>{const k=await menuKey('Hide Toolbar');return k.key==='y'&&k.mask===(command|option);},'menu follows saved shortcut'),'a saved shortcut reaches the menu bar item');
      check(await until(async()=>(await menuKey('New Tab')).key==='','new tab unbound'),'a removed shortcut clears the menu key');
      check((await menuKey('Reload')).key==='r','a command that was not changed keeps its shortcut');
      check((await menuKey('Capture…')).key==='2' && (await Promise.all(['Capture Visible Page','Capture Full Page','Capture in Portrait Mode…'].map(menuKey))).every(item=>item.found && item.key===''),'only Capture… carries ⇧⌘2; the other capture items have no shortcut of their own');
      await layoutCommand(app,'setShortcuts',window,{shortcuts:{}});
      check(await until(async()=>{const k=await menuKey('Hide Toolbar');const t=await menuKey('New Tab');return k.key==='b'&&k.mask===(command|shift)&&t.key==='t';},'defaults restored'),'restoring defaults puts the menu keys back');
    }
    {
      // Whether a local model answers is the machine's business, so only what must hold either way is
      // asserted: grouped by topic or by website, no tab added or lost, and Undo restoring the exact earlier order.
      await layoutCommand(app,'setPowerup',window,{name:'tidyByTopic',select:true});
      const space = async()=>(await layoutCommand(app,'snapshot',window,{sidebar:true}));
      const tabIDs = async()=>(await space()).sidebar.workspace.tabs.map(t=>t.id);
      for (const n of [1,2,3]) await layoutCommand(app,'createTab',window,{url:'http://t'+(n%2)+'.test/'+n,title:'Topic fixture '+n,select:false});
      const before = await tabIDs();
      check(before.length>2,'the Space has more than two tabs, so grouping by topic is attempted');
      await nativeCommand(app,'ui '+JSON.stringify({operation:'tidyTabs',workspace:home}));
      const settled = await until(async()=>{const s=await space();return s.sidebar.canUndoTidy ? s : null;},'topic tidy settled');
      const after = settled.sidebar.workspace.tabs.map(t=>t.id);
      check(after.length===before.length && [...after].sort().join()===[...before].sort().join(),'Tidy Tabs by topic adds and removes no tab');
      const topics = settled.sidebar.workspace.topics ?? [];
      check(topics.every(t=>t.label.length>0 && t.ids.every(id=>after.includes(id))),'every topic section names tabs of this Space');
      await nativeCommand(app,'ui '+JSON.stringify({operation:'undoTidy',workspace:home}));
      check(await until(async()=>{const s=await space();return (await tabIDs()).join()===before.join() && !s.sidebar.canUndoTidy;},'undone topic tidy'),'Undo restores the order from before tidying by topic');
      await layoutCommand(app,'setPowerup',window,{name:'tidyByTopic',select:false});
    }
    {
      // Expand Current Split. Document-level split, so no native pane is needed.
      const left = (await layoutCommand(app,'createTab',window,{url:origin+'/expand-left',title:'Expand left',select:false})).id;
      const right = (await layoutCommand(app,'createTab',window,{url:origin+'/expand-right',title:'Expand right',select:false})).id;
      const splits = ()=>layoutCommand(app,'snapshot',window,{sidebar:true});
      const refusedBefore = app.text.split('Flare: sidebar action was refused').length;
      await nativeCommand(app,'ui '+JSON.stringify({operation:'toggleSplitExpansion'}));
      check(await until(async()=>app.text.split('Flare: sidebar action was refused').length>refusedBefore,'expand refused'),'Expand Current Split is refused when the selected page is not in a split');
      await layoutCommand(app,'placeSplit',window,{id:left,target:right,name:'right',expectedSplits:(await splits()).splits});
      // Select through the native shell, as a click does: a layout-only selectTab never refreshes the sidebar the action checker reads.
      await nativeCommand(app,'ui '+JSON.stringify({operation:'selectPage',record:right}));
      await until(async()=>(await splits()).sidebar.hasSplit===true,'selected page is in the split');
      const group = async()=>(await splits()).splits.groups.find(g=>JSON.stringify(g.root).includes(right));
      const before = JSON.stringify((await group()).root);
      // The action checker reads the sidebar the native shell last published, which can lag the selection: resend only when it was refused.
      const refusalCount = ()=>app.text.split('Flare: sidebar action was refused').length;
      const toggle = async()=>{
        const seen = refusalCount();
        await nativeCommand(app,'ui '+JSON.stringify({operation:'toggleSplitExpansion'}));
        await delay(400);
        return refusalCount()===seen;
      };
      await until(toggle,'expand accepted');
      check(await until(async()=>(await splits()).sidebar.splitExpanded===true,'split expanded'),'the toggleSplitExpansion action expands the selected pane');
      // placeSplit puts the dragged page beside the target, so the pane order is the layout's, not creation order.
      const branch = (await group()).root.branch;
      const focused = branch.children.findIndex(c=>c.tab===right);
      check(branch.weights.length===2 && focused>=0 && branch.weights[focused]===1 && branch.weights[1-focused]<0.01,'the expanded pane takes the area and the other keeps a sliver');
      await until(toggle,'restore accepted');
      check(await until(async()=>(await splits()).sidebar.splitExpanded===false && JSON.stringify((await group()).root)===before,'split restored'),'Restore Split brings back the saved layout');
      await layoutCommand(app,'clearSplit',window,{id:(await group()).id,expectedSplits:(await splits()).splits});
    }
    {
      // Option-drop duplicates a tab. The ui action is what the sidebar row sends.
      const source = (await layoutCommand(app,'createTab',window,{url:origin+'/dup-source',title:'Dup source',select:false})).id;
      const anchor = (await layoutCommand(app,'createTab',window,{url:origin+'/dup-anchor',title:'Dup anchor',select:false})).id;
      const tabs = async()=>(await layoutCommand(app,'snapshot',window)).layout.workspaces.find(w=>w.id===home).tabs;
      const tabsBefore = await tabs();
      await nativeCommand(app,'ui '+JSON.stringify({operation:'dropPages',records:[source],anchor,name:'before',copy:true}));
      const after = await until(async()=>{const t=await tabs();return t.length===tabsBefore.length+1 ? t : null;},'tab duplicated');
      const copyIndex = after.findIndex(t=>!tabsBefore.some(b=>b.id===t.id));
      check(after[copyIndex].url===origin+'/dup-source' && after[copyIndex+1].id===anchor && after.some(t=>t.id===source),'an Option-drop adds a copy before the row and keeps the original');
      await nativeCommand(app,'ui '+JSON.stringify({operation:'dropPages',records:[source],anchor,name:'after',copy:false}));
      const moved = await until(async()=>{const t=await tabs();return t.findIndex(x=>x.id===source)===t.findIndex(x=>x.id===anchor)+1 ? t : null;},'tab moved');
      check(moved.length===after.length,'a drop without the modifier moves the tab and adds none');
    }
    {
      // Group actions of multiple selection. Clicks need a GUI; these are the actions they send.
      const group = [];
      for (const n of [1,2,3]) group.push((await layoutCommand(app,'createTab',window,{url:origin+'/group-'+n,title:'Group '+n,select:false})).id);
      const space = async()=>(await layoutCommand(app,'snapshot',window)).layout.workspaces.find(w=>w.id===home);
      await nativeCommand(app,'ui '+JSON.stringify({operation:'pinPages',records:group.slice(0,2)}));
      check(await until(async()=>{const w=await space();return group.slice(0,2).every(id=>JSON.stringify(w.pinned).includes(id)) ? w : null;},'group pinned'),'Pin N Tabs pins every chosen tab in one action');
      await nativeCommand(app,'ui '+JSON.stringify({operation:'favoritePages',records:[group[2]]}));
      check(await until(async()=>(await space()).favorites.some(f=>f.id===group[2]),'group favorited'),'Add N Tabs to Favorites adds the chosen tab');
      // Move into the Space the suite already made; creating another would change the Space count later assertions rely on.
      const target = (await layoutCommand(app,'snapshot',window)).layout.workspaces.find(w=>w.id!==home).id;
      const movers = [];
      for (const n of [1,2]) movers.push((await layoutCommand(app,'createTab',window,{url:origin+'/mover-'+n,title:'Mover '+n,select:false})).id);
      await nativeCommand(app,'ui '+JSON.stringify({operation:'movePages',records:movers,workspace:target}));
      check(await until(async()=>{const w=(await layoutCommand(app,'snapshot',window)).layout.workspaces.find(x=>x.id===target);return movers.every(id=>w.tabs.some(t=>t.id===id)) ? w : null;},'group moved'),'Move N Tabs moves every chosen tab to the other Space');
    }
    {
      // A Favorite takes part in a split drop. Layout level; the native pane is not opened here.
      const tile = (await layoutCommand(app,'createTab',window,{url:origin+'/split-favorite',title:'Split favorite',select:false})).id;
      await layoutCommand(app,'favorite',window,{id:tile,url:origin+'/split-favorite'});
      const opener = (await layoutCommand(app,'createTab',window,{url:origin+'/split-opener',title:'Split opener',select:false})).id;
      const state = ()=>layoutCommand(app,'snapshot',window);
      const placed = await layoutCommand(app,'placeSplit',window,{id:opener,target:tile,name:'right',expectedSplits:(await state()).splits});
      const group = placed.splits.groups.find(g=>JSON.stringify(g.root).includes(tile));
      check(group && JSON.stringify(group.root).includes(opener),'a tab dropped on a Favorite splits with it in the saved layout');
      await layoutCommand(app,'clearSplit',window,{id:group.id,expectedSplits:placed.splits});
    }
    {
      // Open N Tabs in Split View. The ui action is what the group menu sends; the native shell
      // opens each pane and joins it to the one before.
      const chosen = [];
      for (const n of [1,2,3]) chosen.push((await layoutCommand(app,'createTab',window,{url:origin+'/chosen-'+n,title:'Chosen '+n,select:false})).id);
      const snap = ()=>layoutCommand(app,'snapshot',window);
      const refusals = ()=>app.text.split('Flare: sidebar action was refused').length;
      const leaves = n=>n.tab ? [n.tab] : n.branch.children.flatMap(leaves);
      const groupOf = async id=>(await snap()).splits.groups.find(g=>leaves(g.root).includes(id));
      // Choosing a page refreshes the sidebar facts the action checker reads.
      await nativeCommand(app,'ui '+JSON.stringify({operation:'selectPage',record:chosen[0]}));
      const send = async records=>{const seen=refusals();await nativeCommand(app,'ui '+JSON.stringify({operation:'splitPages',records}));await delay(400);return refusals()===seen;};
      check(!(await send([chosen[0]])),'Open N Tabs in Split View is refused for a single tab');
      await until(()=>send(chosen),'split chain accepted');
      if (!(await nativeCommand(app,'status'))[0].nestedSplit.available) {
        // Stock native splitting is absent in this build (run with --nested-splits for the pane chain): the shell must say so,
        // keep no pending split, and save no group.
        const reported = await until(async()=>{const r=(await nativeCommand(app,'status'))[0];return r.problem?.includes('does not support joining pages') ? r : null;},'unsupported split reported');
        check(reported.pendingSplit===null && !(await groupOf(chosen[0])),'without native split support Open N Tabs in Split View says so and saves no split');
        await nativeCommand(app,'ui '+JSON.stringify({operation:'dismissProblem'}));
      } else {
        const made = await until(async()=>{const g=await groupOf(chosen[0]);return g && leaves(g.root).length===3 ? g : null;},'three tabs split');
        check(leaves(made.root).join()===chosen.join(),'the chosen tabs open as one split in sidebar order');
        check(await until(async()=>(await nativeCommand(app,'status'))[0].selectedPage===chosen[0],'first tab shown'),'the first chosen tab is shown when the split is ready');
        const extra = (await layoutCommand(app,'createTab',window,{url:origin+'/chosen-extra',title:'Chosen extra',select:false})).id;
        await nativeCommand(app,'ui '+JSON.stringify({operation:'selectPage',record:chosen[1]}));
        await delay(400);
        check(!(await send([chosen[0],extra])),'tabs already in a split cannot be chosen for another');
        await nativeCommand(app,'ui '+JSON.stringify({operation:'separateSplit',record:chosen[0]}));
        check(await until(async()=>!(await groupOf(chosen[0])),'split separated'),'the split is separated so later checks start without it');
      }
    }
    const longTitle = 'Inbox (3) - Fixture Mail | Example Company';
    const named = (await layoutCommand(app,'createTab',window,{url:origin+'/mail',title:longTitle,select:false})).id;
    await layoutCommand(app,'favorite',window,{id:named,url:origin+'/mail'});
    const favoriteNamed = async()=>(await layoutCommand(app,'snapshot',window)).layout.workspaces.find(w=>w.id===home).favorites.find(f=>f.id===named);
    await nativeCommand(app,'ui '+JSON.stringify({operation:'tidyTitles',workspace:home}));
    const tidiedPage = await until(async()=>{const f=await favoriteNamed();return f?.customTitle ? f : null;},'tidied title');
    check(tidiedPage.customTitle.length<longTitle.length && tidiedPage.title===longTitle,'Tidy Pinned Titles gives a Favorite a shorter name and keeps its page title');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'undoTidyTitles',workspace:home}));
    check(await until(async()=>!(await favoriteNamed()).customTitle,'cleared title'),'Undo Tidy Titles clears only the names it gave');
    const kind = async id=>(await layoutCommand(app,'pageInfo',window,{id})).page.kind;
    const mover = (await layoutCommand(app,'snapshot',window)).layout.workspaces.find(w=>w.id===home).tabs.find(t=>t.url==='http://b.test/1').id;
    await nativeCommand(app,'ui '+JSON.stringify({operation:'placePage',record:mover,name:'pinned'}));
    check(await until(async()=>await kind(mover)==='pinned','dropped into pins'),'dropping a tab into the pinned area pins it');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'placePage',record:mover,name:'favorites',anchor:named}));
    const favs = await until(async()=>{const w=(await layoutCommand(app,'snapshot',window)).layout.workspaces.find(w=>w.id===home);return await kind(mover)==='favorite' ? w.favorites.map(f=>f.id) : null;},'dropped on Favorites');
    check(favs.indexOf(mover)===favs.indexOf(named)-1,'dropping a pinned page on a Favorite places it before that Favorite');
    const tabsNow = await order();
    await nativeCommand(app,'ui '+JSON.stringify({operation:'placePage',record:mover,name:'regular',anchor:tabsNow[0]}));
    check(await until(async()=>(await order())[0]===mover,'dropped on a tab'),'dropping a Favorite on an open tab makes it an open tab before that tab');
    const folderCount = async()=>JSON.stringify((await layoutCommand(app,'snapshot',window)).layout.workspaces.find(w=>w.id===home)).split('"children"').length;
    const outer = (await layoutCommand(app,'createTab',window,{url:origin+'/outer',title:'Outer pin',select:false})).id;
    await layoutCommand(app,'pin',window,{id:outer,url:origin+'/outer'});
    const beforeFolders = await folderCount();
    await nativeCommand(app,'ui '+JSON.stringify({operation:'createFolder'}));
    await until(async()=>await folderCount()>beforeFolders,'folder created');
    const pinsJSON = async()=>(await layoutCommand(app,'snapshot',window)).layout.workspaces.find(w=>w.id===home);
    const findFolder = w=>{let hit;JSON.stringify(w,(k,v)=>{if(v&&typeof v==='object'&&Array.isArray(v.children)&&v.name==='New Folder')hit=v;return v;});return hit;};
    const folder = findFolder(await pinsJSON());
    check(folder?.children.length===0,'New Folder adds an empty pinned folder');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'placePage',record:mover,name:'pinned',folder:folder.id}));
    check(await until(async()=>JSON.stringify(findFolder(await pinsJSON()).children).includes(mover),'into folder'),'dropping a page on a folder puts it inside that folder');
    const anchorPin = (await layoutCommand(app,'createTab',window,{url:origin+'/pin-anchor',title:'Pin anchor',select:false})).id;
    await layoutCommand(app,'pin',window,{id:anchorPin,url:origin+'/pin-anchor'});
    await nativeCommand(app,'ui '+JSON.stringify({operation:'placePage',record:anchorPin,name:'pinned',folder:folder.id}));
    await until(async()=>JSON.stringify(findFolder(await pinsJSON()).children).includes(anchorPin),'second page into folder');
    check(JSON.stringify(await pinsJSON()).indexOf(outer)<JSON.stringify(await pinsJSON()).indexOf('"New Folder"'),'a new folder goes after existing pins');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'placePage',record:folder.id,name:'pinned',anchor:outer}));
    check(await until(async()=>{const w=await pinsJSON();const s=JSON.stringify(w);return s.indexOf('"New Folder"')<s.indexOf(outer) && JSON.stringify(findFolder(w).children).includes(mover);},'folder moved'),'a dragged folder moves before a pinned page and keeps its pages');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'renameFolder',folder:folder.id,name:'Reading'}));
    check(await until(async()=>{let hit;JSON.stringify(await pinsJSON(),(k,v)=>{if(v&&v.id===folder.id&&Array.isArray(v.children))hit=v;return v;});return hit?.name==='Reading';},'renamed folder'),'Rename Folder saves the new name');
    const refusedPlace = app.text.split('Flare: sidebar action was refused').length;
    await nativeCommand(app,'ui '+JSON.stringify({operation:'placePage',record:mover,name:'elsewhere'}));
    check(app.text.split('Flare: sidebar action was refused').length>refusedPlace,'a drop with an unknown destination is refused');
    {
      // Delete Folder. Archiving removes the folder and its pages from the Space.
      await nativeCommand(app,'ui '+JSON.stringify({operation:'deleteFolder',folder:folder.id,name:'close'}));
      check(await until(async()=>{const s=JSON.stringify(await pinsJSON());return !s.includes(folder.id)&&!s.includes(mover)&&!s.includes(anchorPin);},'folder deleted'),'Delete Folder and Archive Pages removes the folder and archives its pages');
      const refusedDelete = app.text.split('Flare: sidebar action was refused').length;
      await nativeCommand(app,'ui '+JSON.stringify({operation:'deleteFolder',folder:folder.id,name:'close'}));
      await nativeCommand(app,'ui '+JSON.stringify({operation:'deleteFolder',folder:outer,name:'keep'}));
      check(app.text.split('Flare: sidebar action was refused').length>=refusedDelete+2,'Delete Folder refuses a folder that is gone and a page that is not a folder');
    }
    {
      // the Spaces menu's keys and its items move between Spaces.
      const menuKey2 = async title=>{app.child.stdin.write('menu-key '+title+'\n');return until(()=>app.menuReports.shift(),'menu key '+title);};
      const next = await menuKey2('Next Space'), prev = await menuKey2('Previous Space'), go1 = await menuKey2('Go to Space 1'), go9 = await menuKey2('Go to Space 9');
      check(next.found&&next.key===']'&&next.mask===((1<<20)|(1<<19))&&prev.found&&prev.key==='['&&prev.mask===((1<<20)|(1<<19)),'Next and Previous Space carry the WebKit app\'s shortcuts');
      check(go1.found&&go1.key==='1'&&go1.mask===(1<<18)&&go9.found&&go9.key==='9'&&go9.mask===(1<<18),'Go to Space N carries Control+N');
      const workspaceNow = async()=>(await nativeCommand(app,'status'))[0].workspace;
      const spaces = (await layoutCommand(app,'snapshot',window,{sidebar:true})).sidebar.spaces.map(s=>s.id);
      check(spaces.length>=2,'two Spaces exist for the Spaces menu check');
      app.child.stdin.write('menu-perform Go to Space 1\n');
      check(await until(async()=>(await workspaceNow())===spaces[0],'go to space 1'),'Go to Space 1 selects the first Space');
      app.child.stdin.write('menu-perform Next Space\n');
      check(await until(async()=>(await workspaceNow())===spaces[1],'next space'),'Next Space selects the following Space');
      app.child.stdin.write('menu-perform Previous Space\n');
      check(await until(async()=>(await workspaceNow())===spaces[0],'previous space'),'Previous Space goes back');
      app.child.stdin.write('menu-perform Go to Space 9\n');
      await new Promise(r=>setTimeout(r,600));
      check((await workspaceNow())===spaces[0],'a numbered Space that does not exist does nothing');
      await nativeCommand(app,'ui '+JSON.stringify({operation:'selectWorkspace',workspace:home}));
    }
    await nativeCommand(app,'ui '+JSON.stringify({operation:'selectPage',record:unloaded}));

    const secondTarget = await app.cdp.send('Target.createTarget',{url:origin+'/window-two',newWindow:true});
    const twoWindows = await until(async()=>{const r=await nativeCommand(app,'status');return r.length===2 && r.every(w=>w.layoutWindow) ? r : null;},'second registered normal window');
    const secondWindow = twoWindows.find(w=>w.layoutWindow!==window);
    check(secondWindow.layoutWindow!==window,'normal windows have independent presentation identities');
    await nativeCommand(app,'ui-at '+JSON.stringify({window:secondWindow.layoutWindow,action:{operation:'selectWorkspace',workspace:home}}));
    await nativeCommand(app,'ui-at '+JSON.stringify({window:secondWindow.layoutWindow,action:{operation:'selectPage',record:unloaded}}));
    const sharedViews = await until(async()=>{const r=await nativeCommand(app,'status');return r.length===2 && r.every(w=>w.bindings.some(b=>b.record===unloaded)) ? r : null;},'same saved page in separate native windows');
    const viewIDs = sharedViews.map(w=>w.bindings.find(b=>b.record===unloaded).native);
    check(new Set(viewIDs).size===2,'two windows share one saved page identity with separate live Chromium views');
    await nativeCommand(app,'ui-at '+JSON.stringify({window:secondWindow.layoutWindow,action:{operation:'selectWorkspace',workspace:projects}}));
    const independent = await until(async()=>{const r=await nativeCommand(app,'status');return r.find(w=>w.layoutWindow===secondWindow.layoutWindow)?.workspace===projects ? r : null;},'second window selects another Space');
    check(independent.find(w=>w.layoutWindow===window).workspace===home,'switching the second window does not change the first window selection');
    // Quit with both windows open: restart reopens each with its own identity and Space.
    const secondSelection = independent.find(w=>w.layoutWindow===secondWindow.layoutWindow).selectedPage;
    const secondChrome = (await app.cdp.send('Browser.getWindowForTarget',{targetId:secondTarget.targetId})).windowId;
    const placed = {left:140,top:160,width:900,height:640};
    await app.cdp.send('Browser.setWindowBounds',{windowId:secondChrome,bounds:{windowState:'normal',...placed}});
    await delay(500);
    const before = (await app.cdp.send('Browser.getWindowBounds',{windowId:secondChrome})).bounds;
    await stop(app);
    app = await start(profile,false,true);
    const restored = await until(async()=>{const r=await nativeCommand(app,'status');const p=r.find(w=>w.layoutWindow===window);return r.length===2 && p?.bindings.some(b=>b.record===unloaded) && r.every(w=>w.layoutWindow) ? r : null;},'both windows restored');
    report = restored.find(w=>w.layoutWindow===window);
    check(report.workspace===home && report.selectedPage===unloaded,'restart restores primary window, Space and saved-page identity');
    const reopened = restored.find(w=>w.layoutWindow!==window);
    check(reopened.layoutWindow===secondWindow.layoutWindow && reopened.workspace===projects,'restart reopens the additional window with its identity and Space');
    if (secondSelection) check(await until(async()=>(await nativeCommand(app,'status')).find(w=>w.layoutWindow===secondWindow.layoutWindow)?.bindings.some(b=>b.record===secondSelection),'additional window page'),'the additional window loads its own selected page');
    check(app.text.includes('restoring 1 additional windows'),'only windows open at quit are restored');
    const restoredPages = (await app.cdp.targets()).filter(t=>t.type==='page');
    const chromeWindows = new Set();
    for (const t of restoredPages) chromeWindows.add((await app.cdp.send('Browser.getWindowForTarget',{targetId:t.targetId})).windowId);
    const bounds = [];
    for (const id of chromeWindows) bounds.push((await app.cdp.send('Browser.getWindowBounds',{windowId:id})).bounds);
    check(bounds.some(b=>Math.abs(b.left-before.left)<2 && Math.abs(b.top-before.top)<2 && Math.abs(b.width-before.width)<2 && Math.abs(b.height-before.height)<2),
      'the additional window returns at its saved position and size');
    // Closing the additional window before quitting removes it from the next session.
    const pages = (await app.cdp.targets()).filter(t=>t.type==='page');
    const windowOf = async t => (await app.cdp.send('Browser.getWindowForTarget',{targetId:t.targetId})).windowId;
    const primaryChrome = await windowOf(pages.find(t=>t.url===origin+'/saved'));
    for (const t of pages) if (await windowOf(t)!==primaryChrome) await app.cdp.send('Target.closeTarget',{targetId:t.targetId});
    await until(async()=>{const r=await nativeCommand(app,'status');return r.length===1 && r[0].layoutWindow===window ? r : null;},'additional window closed');
    await stop(app);
    // Flare's settings point the assistant at the fixture's stand-in model; Powerups stay at their defaults.
    await fs.writeFile(path.join(profile,'FlareLayout','settings.json'),JSON.stringify({version:1,assistantEndpoint:origin,assistantModel:'fixture'}));
    app = await start(profile,false,true);
    report = await until(async()=>{const r=await nativeCommand(app,'status');return r.length===1 && r[0].bindings.some(b=>b.record===unloaded) ? r[0] : null;},'primary restored alone');
    await delay(1500);
    check((await nativeCommand(app,'status')).length===1 && !app.text.includes('restoring 1 additional windows'),'a window closed before quit is not reopened');
    snapshot = await layoutCommand(app,'snapshot',window);
    check(snapshot.layout.workspaces.length===2 && snapshot.layout.workspaces.find(w=>w.id===home).name==='Personal','restart retains edits made through the shared SwiftUI sidebar');
    const downloadDir = profile+'-downloads';
    await fs.mkdir(downloadDir,{recursive:true});
    check(!(await layoutCommand(app,'downloadName',window,{name:'download.pdf',title:'Quarterly Report',url:origin+'/download-generic'})).fileName,'Tidy Downloads is off by default');
    await layoutCommand(app,'setTidyDownloads',window,{select:true});
    const expected = (await layoutCommand(app,'downloadName',window,{name:'download.pdf',title:'Quarterly Report',url:origin+'/download-generic'})).fileName;
    check(expected && expected!=='download.pdf' && expected.includes('Quarterly Report'),'Tidy Downloads names a generic download after its page');
    // An existing file with that name must survive; the download takes the next free name.
    await fs.writeFile(path.join(downloadDir,expected),'keep me');
    const reportTarget = (await app.cdp.targets()).find(t=>t.type==='page' && t.url.startsWith(origin));
    const reportSession = await app.cdp.attach(reportTarget.targetId);
    await app.cdp.send('Page.navigate',{url:origin+'/report'},reportSession);
    await until(()=>app.cdp.evaluate(reportSession,`document.title==='Quarterly Report'`),'report page');
    await delay(500);
    await app.cdp.evaluate(reportSession,`document.getElementById('get').click(),true`);
    const saved = await until(async()=>(await fs.readdir(downloadDir)).find(n=>n.endsWith('.pdf') && n!==expected),'tidied download');
    check(saved.includes('Quarterly Report') && saved.includes('(1)'),'a real download is saved under the page name without replacing an existing file');
    check(await fs.readFile(path.join(downloadDir,expected),'utf8')==='keep me','the existing file is unchanged');
    await layoutCommand(app,'setTidyDownloads',window,{select:false});
    check(!(await layoutCommand(app,'downloadName',window,{name:'download.pdf',title:'Quarterly Report',url:origin+'/download-generic'})).fileName,'switching Tidy Downloads off keeps Chrome\'s name');
    {
      // Where a download goes, the list Chromium's handler feeds, and pause, resume, cancel and
      // retry. Files only ever reach folders inside this run's temporary directory; Open and Reveal are simulated by the
      // app's test controls, so no application or Finder window opens.
      const chosenDir = path.join(root,'chosen-downloads');
      const dl = async (action,id,isPrivate=false)=>{
        app.child.stdin.write(`download ${action}${id?' '+id:''}${isPrivate?' private':''}\n`);
        return until(()=>app.layoutReports.shift(),'download '+action);
      };
      const rows = async (isPrivate=false)=>(await layoutCommand(app,'downloads',window,{isPrivate})).downloads;
      const rowNamed = async (name,isPrivate=false)=>(await rows(isPrivate)).find(r=>r.filename===name);
      const fileExists = f=>fs.stat(f).then(()=>true,()=>false);
      const real = async f=>fs.realpath(f).catch(()=>f);
      // A real click: Chrome limits downloads a page starts without a user gesture to one.
      const pressLink = async (session,id)=>{
        const [x,y] = await app.cdp.evaluate(session,`(()=>{const r=document.getElementById(${JSON.stringify(id)}).getBoundingClientRect();return [r.x+r.width/2,r.y+r.height/2]})()`);
        for (const type of ['mousePressed','mouseReleased']) await app.cdp.send('Input.dispatchMouseEvent',{type,x,y,button:'left',clickCount:1},session);
      };
      const click = id=>pressLink(reportSession,id);
      // The same click with the Command key held: Chrome opens the link in a new tab (disposition 4).
      const commandClick = async (session,id)=>{
        const [x,y] = await app.cdp.evaluate(session,`(()=>{const r=document.getElementById(${JSON.stringify(id)}).getBoundingClientRect();return [r.x+r.width/2,r.y+r.height/2]})()`);
        for (const type of ['mousePressed','mouseReleased']) await app.cdp.send('Input.dispatchMouseEvent',{type,x,y,button:'left',clickCount:1,modifiers:4},session);
      };
      let privateDownloadTarget;
      try {
        await fs.mkdir(chosenDir);
        await app.cdp.send('Page.navigate',{url:origin+'/downloads'},reportSession);
        await until(()=>app.cdp.evaluate(reportSession,`!!document.getElementById('small') && document.readyState==='complete'`),'downloads page');
        await layoutCommand(app,'setSetting',window,{name:'downloadFolder',value:chosenDir});
        await click('small');
        check(await until(()=>fs.readFile(path.join(downloadDir,'flare-small.txt'),'utf8').then(t=>t==='Flare small download'),'test folder download'),'the test download folder is authoritative: a chosen folder setting does not redirect a download');
        check(!(await fileExists(path.join(chosenDir,'flare-small.txt'))) && (await fs.readdir(chosenDir)).length===0,'a download with a chosen destination setting does not land in the chosen folder');
        const small = await until(async()=>{const r=await rowNamed('flare-small.txt');return r?.state==='completed'?r:null;},'small download listed');
        check(await real(small.path)===await real(path.join(downloadDir,'flare-small.txt')) && small.exists,'the finished download is listed as completed at its saved path');
        await click('small');
        check(await until(()=>fileExists(path.join(downloadDir,'flare-small (1).txt')),'numbered name'),'a repeated download takes the next free name and never replaces a file');
        check(await fs.readFile(path.join(downloadDir,'flare-small.txt'),'utf8')==='Flare small download','the file already in place is unchanged');
        // The folder is gone: the test folder still decides (the switch is authoritative for the process).
        await fs.rm(chosenDir,{recursive:true,force:true});
        await fs.rm(path.join(downloadDir,'flare-small.txt'),{force:true});
        await click('small');
        check(await until(()=>fs.readFile(path.join(downloadDir,'flare-small.txt'),'utf8').then(t=>t==='Flare small download'),'fallback download'),'a chosen folder that no longer exists falls back to the default folder');
        check(!(await fileExists(chosenDir)),'the missing chosen folder is not recreated');
        await fs.mkdir(chosenDir);
        await layoutCommand(app,'setSetting',window,{name:'askWhereToSave',value:'true'});
        const planned = (await layoutCommand(app,'downloadPlan',window,{name:'x.bin',path:downloadDir})).download;
        check(planned.ask===true && planned.intervene===true && planned.path===path.join(chosenDir,'x.bin'),'ask where to save is passed to the handler with the chosen folder');
        await layoutCommand(app,'setSetting',window,{name:'askWhereToSave'});
        // A running download in the list, paused for longer than the server takes to send it, then resumed.
        await click('slow');
        const running = await until(async()=>{const r=await rowNamed('flare-slow-a.bin');return r?.state==='inProgress' && r.progress>0 && r.canPause ? r : null;},'slow download running');
        check(running.canCancel && !running.canResume,'a running download is listed with its progress and can be paused or cancelled');
        const paused = await dl('pause',running.id);
        check(paused.ok && paused.downloadNatives?.[0]?.action==='pause','Pause is carried out against the running Chromium download');
        const stopped = await until(async()=>{const r=await rowNamed('flare-slow-a.bin');return r?.state==='paused'?r:null;},'download paused');
        check(stopped.canResume && stopped.canCancel,'a paused download offers Resume and Cancel');
        await delay(4500);
        check((await rowNamed('flare-slow-a.bin')).state==='paused','a paused download stays paused after the server has sent every byte');
        const resumed = await dl('resume',running.id);
        check(resumed.ok && resumed.downloadNatives?.[0]?.action==='resume','Resume is carried out against the same Chromium download');
        const done = await until(async()=>{const r=await rowNamed('flare-slow-a.bin');return r?.state==='completed'?r:null;},'resumed download completes',30000);
        check((await rows()).filter(r=>r.filename==='flare-slow-a.bin').length===1 && (await fs.stat(done.path)).size===24*256*1024,'the resumed download finishes complete in the same entry');
        // Cancel, then Retry from the address into the same entry.
        await click('slow2');
        const second = await until(async()=>{const r=await rowNamed('flare-slow-b.bin');return r?.state==='inProgress' && r.progress>0 ? r : null;},'second slow download running');
        const cancelled = await dl('cancel',second.id);
        check(cancelled.ok && cancelled.downloadNatives?.[0]?.action==='cancel','Cancel is carried out against the running download');
        const cancelledRow = await until(async()=>{const r=await rowNamed('flare-slow-b.bin');return r?.state==='cancelled'?r:null;},'download cancelled');
        check(cancelledRow.canRetry && !cancelledRow.canResume,'a cancelled download offers Retry, not Resume');
        const entries = (await rows()).length, hitsBefore = slowDownloadHits.b;
        const retried = await dl('retry',second.id);
        check(retried.ok && retried.downloadNatives?.[0]?.action==='retry','Retry starts the download again from its address');
        const again = await until(async()=>{const r=await rowNamed('flare-slow-b.bin');return r?.state==='completed'?r:null;},'retried download completes',30000);
        check(again.id===second.id && (await rows()).length===entries && slowDownloadHits.b>hitsBefore,'the retried download completes in the same entry after asking the server again');
        // The list's own actions.
        const opened = await dl('open',done.id), revealed = await dl('reveal',done.id);
        check(opened.ok && path.basename(opened.downloadFile)==='flare-slow-a.bin' && revealed.ok && revealed.downloadFile===opened.downloadFile,'Open and Reveal in Finder name the saved file (simulated: no application or Finder window opens)');
        await fs.rm(small.path,{force:true});
        const moved = await dl('open',small.id);
        check(moved.ok===false && moved.error.code==='download' && (await dl('reveal',small.id)).ok===false,'a file that is no longer where Flare saved it cannot be opened or revealed');
        const panel = await nativeCommand(app,'show-downloads');
        check(panel.length===1,'the Downloads window opens over the list');
        await nativeCommand(app,'close-downloads');
        const removed = await dl('remove',again.id);
        check(removed.ok && !(await rows()).some(r=>r.id===again.id) && await fileExists(again.path),'Remove Entry drops the entry and leaves the file on disk');
        const cleared = await dl('clear');
        check(cleared.ok && (await rows()).every(r=>r.state==='inProgress') && await fileExists(done.path),'Clear Finished Entries empties the stopped entries and leaves their files');
        const stale = await dl('open',again.id);
        check(stale.ok===false && stale.error.code==='download','an entry that is gone cannot be opened');
        // A download link opened in a new tab (Command-click) lives in a tab Chrome closes at once; the download used to die with it
        // (the server saw the client close after the first chunk) and never reached the list. It restarts from the opener.
        await commandClick(reportSession,'slow3');
        const fromTab = await until(async()=>{const r=await rowNamed('flare-slow-c.bin');return r?.state==='completed'?r:null;},'download from a new tab completes',30000);
        check((await fs.stat(fromTab.path)).size===24*256*1024 && (await rows()).filter(r=>r.filename==='flare-slow-c.bin').length===1,'a download opened in a new tab (Command-click) is not cancelled with that tab: it completes in one list entry');
        check(!(await rows()).some(r=>r.state==='cancelled' && r.filename.startsWith('flare-slow-c')) && (await app.cdp.targets()).filter(t=>t.type==='page' && t.browserContextId===app.context).length===1,'the transient tab is gone and no cancelled entry was left behind');
        await dl('clear');
        // Private windows record in memory only and follow Flare's settings.
        await layoutCommand(app,'setSetting',window,{name:'downloadFolder',value:chosenDir});
        const savedBefore = (await rows()).length;
        await nativeCommand(app,'ui '+JSON.stringify({operation:'command',command:'IDC_NEW_INCOGNITO_WINDOW'}));
        privateDownloadTarget = await until(async()=>(await app.cdp.targets()).find(t=>t.type==='page'&&t.browserContextId!==app.context),'private window for downloads');
        const privateSession = await app.cdp.attach(privateDownloadTarget.targetId);
        await app.cdp.send('Page.navigate',{url:origin+'/downloads'},privateSession);
        await until(()=>app.cdp.evaluate(privateSession,`!!document.getElementById('small') && document.readyState==='complete'`),'private downloads page');
        await pressLink(privateSession,'small');
        const privateRow = await until(async()=>(await rows(true)).find(r=>r.state==='completed'),'private download listed');
        check(path.dirname(await real(privateRow.path))===await real(downloadDir) && (await rows()).length===savedBefore,'a private download is listed apart from the saved list and lands in the test folder');
        const savedText = await fs.readFile(path.join(profile,'FlareLayout','downloads.json'),'utf8');
        check(!savedText.includes(privateRow.filename) && !savedText.includes(privateRow.id),'nothing from a private window is written to the downloads file');
        await app.cdp.send('Target.closeTarget',{targetId:privateDownloadTarget.targetId});
        privateDownloadTarget = null;
        await until(async()=>(await nativeCommand(app,'status')).length===1,'private window closed after download check');
        check(await until(async()=>(await rows(true)).length===0,'private list ended'),'the private list ends with the private session');
      } finally {
        if (privateDownloadTarget) await app.cdp.send('Target.closeTarget',{targetId:privateDownloadTarget.targetId}).catch(()=>{});
        await nativeCommand(app,'close-downloads').catch(()=>{});
        await layoutCommand(app,'setSetting',window,{name:'downloadFolder'}).catch(()=>{});
        await layoutCommand(app,'setSetting',window,{name:'askWhereToSave'}).catch(()=>{});
        await dl('clear').catch(()=>{});
        await app.cdp.send('Page.navigate',{url:origin+'/'},reportSession).catch(()=>{});
      }
    }
    const boostFile = path.join(root,'tint.flareboost');
    await fs.writeFile(boostFile,JSON.stringify({format:'flare-boost',version:1,name:'Tint',origin,css:'html{outline:7px solid rgb(1, 2, 3)}',js:'document.documentElement.dataset.flareBoostRan="yes"'}));
    const imported = await layoutCommand(app,'importBoost',window,{path:boostFile});
    const boostTarget = (await app.cdp.targets()).find(t=>t.type==='page' && t.url.startsWith(origin));
    const boostSession = await app.cdp.attach(boostTarget.targetId);
    const outline = `getComputedStyle(document.documentElement).outlineColor==='rgb(1, 2, 3)'`;
    await app.cdp.send('Page.reload',{},boostSession);
    check(await until(()=>app.cdp.evaluate(boostSession,outline),'Site Style style'),'an imported Site Style restyles its site after the page loads');
    check(await app.cdp.evaluate(boostSession,`document.documentElement.dataset.flareBoostRan!=='yes'`),'an imported Site Style\'s JavaScript does not run until its own switch is turned on');
    const listed = (await layoutCommand(app,'listBoosts',window)).boosts;
    check(listed.length===1 && listed[0].hasScript && listed[0].enabled,'the imported Site Style is listed with its JavaScript marked');
    await layoutCommand(app,'setBoostEnabled',window,{id:imported.id,select:false});
    await app.cdp.send('Page.reload',{},boostSession);
    await delay(1500);
    check(!(await app.cdp.evaluate(boostSession,outline)),'a switched-off Site Style no longer restyles the site');
    const written = await layoutCommand(app,'saveBoost',window,{name:'Written',url:origin,css:'html{outline:5px solid rgb(4, 5, 6)}'});
    await app.cdp.send('Page.reload',{},boostSession);
    check(await until(()=>app.cdp.evaluate(boostSession,`getComputedStyle(document.documentElement).outlineColor==='rgb(4, 5, 6)'`),'written Site Style style'),'a Site Style written in Flare restyles its site');
    await layoutCommand(app,'deleteBoost',window,{id:written.id});
    {
      // JavaScript Site Styles. Registered through DevTools at document start in the isolated world "flare-boost".
      const port = new URL(origin).port, local = `http://localhost:${port}`;
      const alt = http.createServer((req,res)=>{ res.setHeader('Content-Type','text/html'); res.end('<!doctype html><title>Alt leaf</title><p>leaf</p>'); });
      await new Promise(resolve => alt.listen(0,'127.0.0.1',resolve));
      const altOrigin = `http://127.0.0.1:${alt.address().port}`;
      // The engine route (all-frames, document start) is the registration of record: one line per pass with the number of scripts it registered. The DevTools line of the same pass now counts only scripts that must also run in the open document, so it is not the pass's script count.
      const passes = () => [...app.text.matchAll(/all-frames site style scripts (\d+) registered for browser (\d+) \(document-start route engine\)/g)].map(m=>+m[1]);
      const settle = async (action, expected) => {
        const seen = passes().length;
        const reply = await action();
        await until(()=>passes().length>seen && passes().at(-1)===expected,`Site Style scripts registered (${expected})`).catch(error=>{
          console.log('Site Style log lines: '+JSON.stringify(app.text.split('\n').filter(line=>/boost/i.test(line)).slice(-8)));
          throw error;
        });
        return reply;
      };
      const visit = async url => {
        await app.cdp.send('Page.navigate',{url},boostSession);
        await until(()=>app.cdp.evaluate(boostSession,`location.href===${JSON.stringify(url)} && document.readyState==='complete'`),'page '+url);
      };
      const runs = expression => app.cdp.evaluate(boostSession,`(()=>{const r=${expression};return r?r.getAttribute('data-flare-boost-runs'):null})()`);
      const topRuns = () => runs('document.documentElement');
      const frameRuns = () => runs(`document.getElementById('same').contentDocument.documentElement`);
      const bootJS = `(function(){var mark=function(){var r=document.documentElement;if(!r)return false;r.setAttribute('data-flare-boost-runs',String((+r.getAttribute('data-flare-boost-runs')||0)+1));r.setAttribute('data-flare-boost-secret',typeof globalThis.flareBoostSecret);r.setAttribute('data-flare-boost-frame',window===window.top?'top':'frame');return true;};globalThis.flareBoostSecret='only in the Site Style world';window.name='flare-boost-start';if(!mark()){var o=new MutationObserver(function(){if(mark())o.disconnect();});o.observe(document,{childList:true});}})();`;
      const beacon = `new Image().src=${JSON.stringify(origin+'/style-hit')}+'?o='+encodeURIComponent(location.origin);`;
      const importBoost = async (name,site,js) => {
        const file = path.join(root,`${name}.flareboost`);
        await fs.writeFile(file,JSON.stringify({format:'flare-boost',version:1,name,origin:site,css:'',js}));
        return layoutCommand(app,'importBoost',window,{path:file});
      };
      const scripted = await importBoost('Scripted',origin,bootJS);
      const cross = [];
      try {
        await visit(origin+'/style-csp');
        await delay(800);
        check(await topRuns()===null,'a Site Style imported with JavaScript does not run it while its JavaScript switch is off');
        await settle(()=>layoutCommand(app,'setBoostScript',window,{id:scripted.id,select:true}),1);
        await visit(origin+'/style-csp');
        check(await until(async()=>(await topRuns())==='1','Site Style script marker'),'a Site Style\'s script runs on its site');
        check(await app.cdp.evaluate(boostSession,`fetch(location.href).then(r=>r.headers.get('content-security-policy')).then(h=>/script-src 'none'/.test(h))`),'the page under test forbids every script (script-src none)');
        check(await app.cdp.evaluate(boostSession,`document.documentElement.getAttribute('data-flare-boost-secret')`)==='string' && await app.cdp.evaluate(boostSession,`typeof window.flareBoostSecret`)==='undefined','the Site Style script runs despite the page\'s Content-Security-Policy, and the page\'s own window cannot see what the Site Style set');
        check(await until(async()=>(await frameRuns())==='1','same-origin frame marker') && await app.cdp.evaluate(boostSession,`document.getElementById('same').contentDocument.documentElement.getAttribute('data-flare-boost-frame')`)==='frame','a same-origin iframe is covered too, running once in its own document');
        await visit(origin+'/style-csp-two');
        check(await until(async()=>(await topRuns())==='1','second navigation marker'),'a second navigation is covered: the next document runs the script once');
        await app.cdp.evaluate(boostSession,`window.name='stale'`);
        await visit(origin+'/style-open');
        check(await app.cdp.evaluate(boostSession,`document.documentElement.getAttribute('data-name-at-first-script')`)==='flare-boost-start','the Site Style script ran before the page\'s first inline script');
        // Other sites: reported, not required. The beacon travels as an image request, which the fixture records.
        cross.push((await importBoost('Cross site',local,beacon)).id, (await importBoost('Cross port',altOrigin,beacon)).id);
        for (const [index,id] of cross.entries()) await settle(()=>layoutCommand(app,'setBoostScript',window,{id,select:true}),2+index);
        boostHits.length = 0;
        await visit(`${origin}/style-cross?a=${encodeURIComponent(local+'/style-leaf')}&b=${encodeURIComponent(altOrigin+'/style-leaf')}`);
        await delay(2500);
        console.log(`INFO cross-origin iframes: different site (localhost) ${boostHits.includes(local)?'COVERED':'NOT covered'}; different port, same site ${boostHits.includes(altOrigin)?'COVERED':'NOT covered'}; hits ${JSON.stringify(boostHits)}`);
        for (const [index,id] of cross.splice(0).entries()) await settle(()=>layoutCommand(app,'deleteBoost',window,{id}),2-index);
        // Off: the Site Style, its JavaScript switch and the global switch each stop it on the next navigation.
        const seen = async expected => { await visit(origin+'/style-csp'); await delay(800); return await topRuns()===expected; };
        await settle(()=>layoutCommand(app,'setBoostEnabled',window,{id:scripted.id,select:false}),0);
        check(await seen(null),'switching the Site Style off stops its script on the next navigation');
        await settle(()=>layoutCommand(app,'setBoostEnabled',window,{id:scripted.id,select:true}),1);
        check(await seen('1'),'switching it on again runs it on the next navigation');
        await settle(()=>layoutCommand(app,'setBoostScript',window,{id:scripted.id,select:false}),0);
        check(await seen(null),'switching only its JavaScript off stops it on the next navigation');
        await settle(()=>layoutCommand(app,'setBoostScript',window,{id:scripted.id,select:true}),1);
        await settle(()=>nativeCommand(app,'powerup boostsEnabled'),0);
        check(await seen(null),'the global Site Styles switch off stops the script on the next navigation');
        await settle(()=>nativeCommand(app,'powerup boostsEnabled'),1);
        check(await seen('1'),'the global switch on runs it again');
        await settle(()=>layoutCommand(app,'deleteBoost',window,{id:scripted.id}),0);
        check(await seen(null),'a deleted Site Style no longer runs');
      } finally {
        if (!(await layoutCommand(app,'powerups',window)).powerups.boostsEnabled) await nativeCommand(app,'powerup boostsEnabled').catch(()=>{});
        for (const id of [scripted.id,...cross]) await layoutCommand(app,'deleteBoost',window,{id}).catch(()=>{});
        await new Promise(resolve=>alt.close(resolve));
        await app.cdp.send('Page.navigate',{url:origin+'/'},boostSession).catch(()=>{});
      }
    }
    const click = async (session,selector,modifiers=0)=>{
      const [x,y] = await app.cdp.evaluate(session,`(()=>{const r=document.querySelector('${selector}').getBoundingClientRect();return [r.x+r.width/2,r.y+r.height/2]})()`);
      for (const type of ['mousePressed','mouseReleased']) await app.cdp.send('Input.dispatchMouseEvent',{type,x,y,button:'left',clickCount:1,modifiers},session);
    };
    {
      // Page-script features. They run in the page that opened first, selected through the sidebar, and leave
      // it at the fixture address with the Site Style, theme and Powerup settings as they were.
      const port = new URL(origin).port, other = `http://localhost:${port}`;
      const layoutDir = path.join(profile,'FlareLayout'), faviconDir = path.join(layoutDir,'Favicons');
      const faviconFile = o => path.join(faviconDir,createHash('sha256').update(o).digest('hex')+'.png');
      const exists = f => fs.stat(f).then(()=>true,()=>false);
      const goto = async (url)=>{
        await app.cdp.send('Page.navigate',{url},boostSession);
        await until(()=>app.cdp.evaluate(boostSession,`location.href===${JSON.stringify(url)} && document.readyState==='complete'`),'page '+url);
      };
      const powerups = async()=>(await layoutCommand(app,'powerups',window)).powerups;
      const togglePower = async name=>{ await nativeCommand(app,'powerup '+name); };
      const editor = async command=>{
        app.boostReports.length = 0;
        app.child.stdin.write(command+'\n');
        return until(()=>app.boostReports.shift(),'Site Style editor '+command);
      };
      const originalTheme = (await layoutCommand(app,'snapshot',window)).layout.workspaces.find(w=>w.id===home).theme;
      await nativeCommand(app,'ui '+JSON.stringify({operation:'selectWorkspace',workspace:home}));
      await nativeCommand(app,'ui '+JSON.stringify({operation:'selectPage',record:first}));
      await until(async()=>(await nativeCommand(app,'status'))[0].selectedPage===first,'first page selected for the page-script checks');
      const boostIDs = [];
      let privateTarget;
      try {
        // One switch for every Site Style, applied to the open page at once.
        const ring = `getComputedStyle(document.documentElement).outlineColor`;
        await goto(origin+'/');
        boostIDs.push((await layoutCommand(app,'saveBoost',window,{name:'Switch',url:origin,css:'html{outline:6px solid rgb(11, 12, 13)}'})).id);
        await app.cdp.send('Page.reload',{},boostSession);
        check(await until(()=>app.cdp.evaluate(boostSession,`${ring}==='rgb(11, 12, 13)'`),'switch fixture styled'),'a Site Style styles its site while the global switch is on');
        check((await powerups()).boostsEnabled===true,'the global Site Style switch starts on');
        await app.cdp.evaluate(boostSession,'window.switchMarker=1;true');
        await togglePower('boostsEnabled');
        check(await until(()=>app.cdp.evaluate(boostSession,`${ring}!=='rgb(11, 12, 13)'`),'switch off'),'turning Site Styles off removes their styles from the open page without a reload');
        check(await app.cdp.evaluate(boostSession,'window.switchMarker===1') && (await powerups()).boostsEnabled===false,'the page was not reloaded and the setting is saved');
        check((await layoutCommand(app,'listBoosts',window)).boosts.find(b=>b.id===boostIDs[0])?.enabled===true,'the Site Style keeps its own switch while the global one is off');
        await app.cdp.send('Page.reload',{},boostSession);
        await until(()=>app.cdp.evaluate(boostSession,`document.readyState==='complete'`),'reload with Site Styles off');
        await delay(800);
        check(await app.cdp.evaluate(boostSession,`${ring}!=='rgb(11, 12, 13)'`),'a page loaded while Site Styles are off is not styled');
        await togglePower('boostsEnabled');
        check(await until(()=>app.cdp.evaluate(boostSession,`${ring}==='rgb(11, 12, 13)'`),'switch on'),'turning Site Styles back on restyles the open page without a reload');

        // Subframes of any origin, and later same-document navigations.
        await layoutCommand(app,'deleteBoost',window,{id:boostIDs.pop()});
        boostIDs.push((await layoutCommand(app,'saveBoost',window,{name:'Parent',url:origin,css:'html{outline:6px solid rgb(1, 2, 3)}'})).id);
        boostIDs.push((await layoutCommand(app,'saveBoost',window,{name:'Child',url:other,css:'html{outline:6px solid rgb(4, 5, 6)}'})).id);
        await goto(origin+'/frames');
        const frameColor = id=>app.cdp.evaluate(boostSession,`document.documentElement.getAttribute('data-${id}')`);
        check(await until(async()=>await frameColor('same')==='rgb(1, 2, 3)' && await frameColor('cross')==='rgb(4, 5, 6)','frame site styles'),'a Site Style styles a same-origin subframe and a cross-origin subframe by each frame\'s own origin');
        check(await app.cdp.evaluate(boostSession,`${ring}==='rgb(1, 2, 3)'`),'the main frame keeps its own origin\'s Site Style');
        // (Edits made in the Site Styles window call the same restyle as the switch below; a layout-only edit applies at the next load.)
        await layoutCommand(app,'saveBoost',window,{id:boostIDs[1],name:'Child',url:other,css:'html{outline:6px solid rgb(7, 8, 9)}'});
        await app.cdp.send('Page.reload',{},boostSession);
        check(await until(async()=>await frameColor('cross')==='rgb(7, 8, 9)' && await frameColor('same')==='rgb(1, 2, 3)','edited frame site style'),'an edited Site Style styles its origin\'s subframe on the next load and leaves the other origin alone');
        await togglePower('boostsEnabled');
        check(await until(async()=>await frameColor('same')!=='rgb(1, 2, 3)' && await frameColor('cross')!=='rgb(7, 8, 9)','frames off'),'the global switch clears subframes too');
        await togglePower('boostsEnabled');
        check(await until(async()=>await frameColor('same')==='rgb(1, 2, 3)' && await frameColor('cross')==='rgb(7, 8, 9)','frames on'),'and restores them');
        // A single-page app replaces its whole root on a route change; the address change reapplies the Site Style.
        await app.cdp.evaluate(boostSession,`(()=>{const h=document.createElement('html');h.innerHTML='<head></head><body>route</body>';document.replaceChild(h,document.documentElement);history.pushState({},'','/spa-route');return true})()`);
        check(await until(()=>app.cdp.evaluate(boostSession,`location.pathname==='/spa-route' && ${ring}==='rgb(1, 2, 3)'`),'same-document reapply'),'a same-document navigation that replaces the page root gets the Site Style again');
        for (const id of boostIDs.splice(0)) await layoutCommand(app,'deleteBoost',window,{id});

        // Theme data as CSS variables, only when the setting is on.
        const palette = `getComputedStyle(document.documentElement).getPropertyValue('--flare-palette-primary').trim()`;
        const setTheme = primary=>layoutCommand(app,'setWorkspaceTheme',window,{id:home,theme:{primary,secondary:'#8B7A72',intensity:0.35,finish:'solid',angle:45}});
        await setTheme('#72626B');
        await goto(origin+'/');
        check((await powerups()).shareTheme===false && await app.cdp.evaluate(boostSession,`${palette}===''`),'with the setting off the page receives no theme variables');
        await togglePower('shareTheme');
        check(await until(()=>app.cdp.evaluate(boostSession,`${palette}==='#72626B'`),'theme on'),'turning the setting on gives the open page the Space palette');
        check(await app.cdp.evaluate(boostSession,`getComputedStyle(document.documentElement).getPropertyValue('--flare-palette-appearance').trim()!==''`),'the appearance variable is set too');
        await setTheme('#112233');
        check(await until(()=>app.cdp.evaluate(boostSession,`${palette}==='#112233'`),'theme changed'),'changing the Space theme updates the open page');
        await app.cdp.send('Page.reload',{},boostSession);
        check(await until(()=>app.cdp.evaluate(boostSession,`${palette}==='#112233'`),'theme after reload'),'a new page load receives the palette');
        await togglePower('shareTheme');
        check(await until(()=>app.cdp.evaluate(boostSession,`${palette}===''`),'theme off'),'turning the setting off removes the variables from the open page');
        await app.cdp.send('Page.reload',{},boostSession);
        await until(()=>app.cdp.evaluate(boostSession,`document.readyState==='complete'`),'reload with theme sharing off');
        await delay(600);
        check(await app.cdp.evaluate(boostSession,`${palette}===''`),'a page loaded with the setting off receives nothing');
        if (originalTheme) await setTheme(originalTheme.primary);

        // The element picker. The page answers through the message router with the pick's single-use token.
        await goto(origin+'/pick');
        // The page this session drives may not be `first`: select whichever page is visible through it.
        for (const binding of (await nativeCommand(app,'status'))[0].bindings) {
          await nativeCommand(app,'ui '+JSON.stringify({operation:'selectPage',record:binding.record}));
          await delay(400);
          if (await app.cdp.evaluate(boostSession,`document.visibilityState==='visible'`)) break;
        }
        await nativeCommand(app,'ui '+JSON.stringify({operation:'showBoostEditor'}));
        let state = await editor('site style-state');
        check(state.open && state.canPick && !state.picking,'the Site Style editor opens for the page with a Pick button');
        state = await editor('site style-pick');
        check(state.picking,'Pick on Page starts a pick');
        check(await until(()=>app.cdp.evaluate(boostSession,`!!document.querySelector('[data-flare-picker]')`),'picker highlight'),'the page shows the picker highlight');
        await app.cdp.evaluate(boostSession,`window.flareQuery({request:JSON.stringify({token:'forged',selector:'.x'}),onSuccess(){},onFailure(){}});true`);
        await app.cdp.evaluate(boostSession,`window.flareQuery({request:JSON.stringify({selector:'.x'}),onSuccess(){},onFailure(){}});true`);
        await delay(300);
        state = await editor('site style-state');
        check(state.picking && state.hidden.length===0,'a message without the pick\'s token is ignored');
        const [px,py] = await app.cdp.evaluate(boostSession,`(()=>{const r=document.querySelector('#victim').getBoundingClientRect();return [r.x+r.width/2,r.y+r.height/2]})()`);
        await app.cdp.send('Input.dispatchMouseEvent',{type:'mouseMoved',x:px,y:py},boostSession);
        check(await until(()=>app.cdp.evaluate(boostSession,`document.querySelector('[data-flare-picker=label]')?.textContent==='#victim'`),'hover label'),'hovering names the element with its selector');
        for (const type of ['mousePressed','mouseReleased']) await app.cdp.send('Input.dispatchMouseEvent',{type,x:px,y:py,button:'left',clickCount:1},boostSession);
        state = await until(async()=>{const r=await editor('site style-state');return r.hidden.length ? r : null;},'picked selector');
        check(state.hidden.length===1 && state.hidden[0]==='#victim' && !state.picking && state.problem===null,'a click puts exactly the element\'s selector into the Site Style editor');
        check(await app.cdp.evaluate(boostSession,`document.querySelectorAll(${JSON.stringify(state.hidden[0])}).length===1`),'the selector matches one element');
        check(await app.cdp.evaluate(boostSession,`!window.__pageClicked && !window.__trap && !document.querySelector('[data-flare-picker]') && !window.__flarePicker`),'the picking click never reaches the page, page-defined traps never run and nothing is left behind');
        state = await editor('site style-pick');
        await until(()=>app.cdp.evaluate(boostSession,`!!document.querySelector('[data-flare-picker]')`),'second picker');
        for (const type of ['rawKeyDown','keyUp']) await app.cdp.send('Input.dispatchKeyEvent',{type,key:'Escape',code:'Escape',windowsVirtualKeyCode:27},boostSession);
        state = await until(async()=>{const r=await editor('site style-state');return !r.picking ? r : null;},'Escape cancels');
        check(state.hidden.length===1 && await app.cdp.evaluate(boostSession,`!document.querySelector('[data-flare-picker]')`),'Escape ends the pick, removes the highlight and adds nothing');
        await editor('site style-pick');
        await until(()=>app.cdp.evaluate(boostSession,`!!document.querySelector('[data-flare-picker]')`),'third picker');
        await goto(other+'/pick');
        state = await until(async()=>{const r=await editor('site style-state');return !r.picking ? r : null;},'navigation cancels');
        check(state.hidden.length===1,'navigating to another origin ends the pick and adds nothing');
        state = await editor('site style-pick');
        check(!state.picking && state.problem!==null,'a pick cannot start on a page that is not the editor\'s site');
        await nativeCommand(app,'site style-close');
        await goto(origin+'/');

        // Site icons from OnFaviconURLChange through the shared rules and store; private windows keep none.
        await fs.rm(faviconFile(other),{force:true});
        await nativeCommand(app,'ui '+JSON.stringify({operation:'command',command:'IDC_NEW_INCOGNITO_WINDOW'}));
        privateTarget = await until(async()=>(await app.cdp.targets()).find(t=>t.type==='page'&&t.browserContextId!==app.context),'private window for icons');
        const privateSession = await app.cdp.attach(privateTarget.targetId);
        const hitsBefore = faviconHits['/fav-icon.png'] ?? 0;
        await app.cdp.send('Page.navigate',{url:other+'/fav-private'},privateSession);
        check(await until(()=>(faviconHits['/fav-icon.png'] ?? 0)>hitsBefore,'private icon fetched'),'a private page\'s icon is fetched for its sidebar');
        await delay(1500);
        check(!(await exists(faviconFile(other))),'a private window writes no icon to disk');
        await app.cdp.send('Target.closeTarget',{targetId:privateTarget.targetId});
        privateTarget = null;
        await until(async()=>(await nativeCommand(app,'status')).length===1,'private window closed after icon check');
        await goto(other+'/fav-regular');
        check(await until(()=>exists(faviconFile(other)),'regular icon on disk'),'a regular window stores the page\'s declared icon on disk');
        check((await fs.readFile(faviconFile(other))).subarray(0,4).toString('hex')==='89504e47','the stored icon is a PNG');
        await fs.rm(faviconFile(origin),{force:true});
        await goto(origin+'/');
        check(await until(()=>exists(faviconFile(origin)),'fallback icon on disk') && (faviconHits['/favicon.ico'] ?? 0)>=1,'a page that declares no icon gets its same-origin /favicon.ico (the shared loader may answer a repeat from its cache)');

        // Clear this origin's data and reload; another origin is untouched.
        await goto(other+'/');
        await app.cdp.evaluate(boostSession,`document.cookie='flare-other=1; path=/'; localStorage.setItem('flare-other-ls','keep'); caches.open('flare-other-cache').then(c=>c.put('/x',new Response('y')))`);
        await goto(origin+'/');
        const arrange = ()=>app.cdp.evaluate(boostSession,`document.cookie='flare-clear=1; path=/'; localStorage.setItem('flare-ls','keep'); window.dataMarker=1; caches.open('flare-cache').then(c=>c.put('/x',new Response('y'))).then(()=>true)`);
        await arrange();
        await nativeCommand(app,'ui '+JSON.stringify({operation:'clearSiteData',name:'cookies'}));
        check(await until(()=>app.cdp.evaluate(boostSession,`window.dataMarker===undefined && document.readyState==='complete' && !document.cookie.includes('flare-clear')`),'cookies cleared'),'Clear Cookies and Reload removes the site\'s cookies and reloads the page');
        check(await app.cdp.evaluate(boostSession,`localStorage.getItem('flare-ls')==='keep'`) && await app.cdp.evaluate(boostSession,`caches.keys().then(k=>k.includes('flare-cache'))`),'it leaves the same site\'s other storage alone');
        await arrange();
        await nativeCommand(app,'ui '+JSON.stringify({operation:'clearSiteData',name:'cache'}));
        check(await until(()=>app.cdp.evaluate(boostSession,`window.dataMarker===undefined && document.readyState==='complete'`),'cache cleared'),'Clear Cache and Reload reloads the page');
        check(await app.cdp.evaluate(boostSession,`caches.keys().then(k=>k.length===0)`) && await app.cdp.evaluate(boostSession,`document.cookie.includes('flare-clear')`),'it removes the site\'s Cache Storage and keeps its cookies');
        await goto(other+'/');
        check(await app.cdp.evaluate(boostSession,`document.cookie.includes('flare-other=1') && localStorage.getItem('flare-other-ls')==='keep'`) && await app.cdp.evaluate(boostSession,`caches.keys().then(k=>k.includes('flare-other-cache'))`),'another origin on the same host keeps its cookies, storage and caches');
      } finally {
        if (privateTarget) await app.cdp.send('Target.closeTarget',{targetId:privateTarget.targetId}).catch(()=>{});
        await nativeCommand(app,'site style-close').catch(()=>{});
        for (const id of boostIDs.splice(0)) await layoutCommand(app,'deleteBoost',window,{id}).catch(()=>{});
        const now = await powerups().catch(()=>null);
        if (now && now.boostsEnabled===false) await togglePower('boostsEnabled').catch(()=>{});
        if (now && now.shareTheme===true) await togglePower('shareTheme').catch(()=>{});
        await goto(origin+'/').catch(()=>{});
      }
      check((await layoutCommand(app,'snapshot',window)).layout.workspaces.length===2 && (await nativeCommand(app,'status')).length===1,'the page-script checks leave two Spaces and one window');
    // Page capture (region, full page, portrait) and device emulation, through DevTools. Captures go to a private
    // pasteboard and a temporary folder; the user's clipboard is never read or written.
    {
      const captureDir = path.join(root,'captures');
      await fs.mkdir(captureDir,{recursive:true});
      await nativeCommand(app,`capture-pasteboard flare-capture-test-${process.pid}`);
      const facts = ()=>app.cdp.evaluate(boostSession,`({w:innerWidth,h:innerHeight,dpr:devicePixelRatio,y:scrollY,total:document.documentElement.scrollHeight,ua:navigator.userAgent})`);
      const shoot = async fields=>{
        const mark = app.text.length, kind = fields.kind;
        await nativeCommand(app,'capture '+JSON.stringify(fields));
        const found = await until(()=>new RegExp(`Flare: capture (?:not started|${kind} (?:expected (\\d+)x(\\d+) (\\{.*\\})|failed: (.*)))`).exec(app.text.slice(mark)),'capture '+kind);
        if (found[0].includes('not started')) return {refused:true};
        return found[3] ? {expected:[+found[1],+found[2]],delivery:JSON.parse(found[3])} : {failed:found[4]};
      };
      const picture = async name=>decodePNG(await fs.readFile(path.join(captureDir,name)));
      // The browser draws in the display's colour space, so sRGB red reads back as (234, 51, 35) on a P3 screen: a band is
      // recognised by its dominant channel, never by exact values.
      const RED='red', GREEN='green', BLUE='blue';
      const isColor = ([r,g,b],name)=>name==='red'?r>180&&g<110&&b<110:name==='green'?g>180&&r<160&&b<130:b>180&&r<90&&g<90;
      const captureURL = origin+'/capture';
      let emulationRecord = null;
      try {
        await app.cdp.send('Page.navigate',{url:captureURL},boostSession);
        await until(()=>app.cdp.evaluate(boostSession,`location.href===${JSON.stringify(captureURL)} && document.readyState==='complete'`),'capture fixture page');
        const record = await until(async()=>(await layoutCommand(app,'snapshot',window)).layout.workspaces.flatMap(w=>w.tabs).find(t=>t.url===captureURL)?.id,'capture fixture page saved');
        await nativeCommand(app,'ui '+JSON.stringify({operation:'selectPage',record}));
        const base = await facts();
        check(base.total===3000 && base.dpr>=1,'the capture fixture page is 3000 CSS pixels tall');

        // Visible page: the viewport as shown, at the display scale.
        await app.cdp.evaluate(boostSession,'window.scrollTo(0,0);true');
        let result = await shoot({kind:'visible',destinations:'file',path:path.join(captureDir,'visible.png')});
        let shot = await picture('visible.png');
        check(result.delivery?.ok && result.delivery.file && shot.width===result.expected[0] && shot.height===result.expected[1],'a visible capture is saved as a PNG of the size the plan expected');
        check(shot.width===Math.round(base.w*base.dpr) && shot.height===Math.round(base.h*base.dpr),'the visible capture is the page viewport times the display scale, from the page\'s own measurements');
        check(isColor(shot.pixel(5,5),RED) && isColor(shot.pixel(shot.width-5,Math.min(shot.height-5,Math.round(500*base.dpr))),RED),'a capture at the top of the page shows its top band');
        // Scroll offset: the same visible capture lower down shows different content.
        await app.cdp.evaluate(boostSession,'window.scrollTo(0,650);true');
        check((await facts()).y===650 && base.h<1500,'the page is scrolled to 650 with a viewport shorter than the green band');
        await shoot({kind:'visible',destinations:'file',path:path.join(captureDir,'visible-scrolled.png')});
        shot = await picture('visible-scrolled.png');
        check(isColor(shot.pixel(5,5),GREEN) && isColor(shot.pixel(shot.width-5,shot.height-5),GREEN),'a capture after scrolling shows the part of the page that is visible');

        // Region: view points plus the scroll offset reach the right document position.
        await app.cdp.evaluate(boostSession,'window.scrollTo(0,400);true');
        const at400 = await facts();
        check(at400.y===400,'the page is scrolled to 400 before the region capture');
        result = await shoot({kind:'region',region:[10,150,120,100],destinations:'file',path:path.join(captureDir,'region.png')});
        shot = await picture('region.png');
        const dpr = base.dpr;
        check(result.delivery?.ok && shot.width===result.expected[0] && shot.height===result.expected[1] && shot.width===Math.round(120*dpr) && shot.height===Math.round(100*dpr),'a dragged region is saved at its own size times the display scale');
        // Document y 550..650 spans the red/green boundary at 600: view y 150..250, boundary 50 points into the picture.
        check(isColor(shot.pixel(5,Math.round(40*dpr)),RED) && isColor(shot.pixel(5,Math.round(60*dpr)),GREEN),'a region under scroll covers the document rows it was dragged over, not the top of the page');
        check((await facts()).y===400,'a region capture does not move the page');
        result = await shoot({kind:'region',region:[10,10,4,4],destinations:'file',path:path.join(captureDir,'tiny.png')});
        check(result.failed?.includes('too small') && !(await fs.stat(path.join(captureDir,'tiny.png')).catch(()=>null)),'a click-sized region is refused and writes nothing');
        result = await shoot({kind:'region',region:[0,0,40,40],destinations:'file',path:'relative.png'});
        check(result.delivery && !result.delivery.ok && !result.delivery.file,'a relative output path is refused');

        // Full page, from a scrolled position: the whole document from its top, and the scroll position is left alone.
        await app.cdp.evaluate(boostSession,'window.scrollTo(0,1100);true');
        result = await shoot({kind:'fullPage',destinations:'file',path:path.join(captureDir,'full.png')});
        shot = await picture('full.png');
        check(result.delivery?.ok && shot.width===result.expected[0] && shot.height===result.expected[1] && shot.height===Math.round(3000*dpr),'a full-page capture is as tall as the whole document');
        check(isColor(shot.pixel(5,5),RED) && isColor(shot.pixel(5,Math.round(1000*dpr)),GREEN) && isColor(shot.pixel(5,Math.round(2500*dpr)),BLUE),'a full-page capture shows every band of the page, top to bottom');
        check((await facts()).y===1100,'a full-page capture leaves the page where the user scrolled it');
        // A very tall page is scaled down to the shared pixel limit.
        const tallURL = origin+'/capture-tall';
        await app.cdp.send('Page.navigate',{url:tallURL},boostSession);
        await until(()=>app.cdp.evaluate(boostSession,`location.href===${JSON.stringify(tallURL)} && document.readyState==='complete'`),'tall capture page');
        result = await shoot({kind:'fullPage',destinations:'file',path:path.join(captureDir,'tall.png')});
        shot = await picture('tall.png');
        check(result.delivery?.ok && shot.width===result.expected[0] && shot.height===result.expected[1] && shot.height<=16384 && shot.height<12000*dpr,'a very tall page is scaled down to the pixel limit instead of being cut off');
        check(isColor(shot.pixel(5,5),RED) && isColor(shot.pixel(5,shot.height-5),BLUE),'the scaled capture still reaches the bottom of the page');
        await app.cdp.send('Page.navigate',{url:captureURL},boostSession);
        await until(()=>app.cdp.evaluate(boostSession,`location.href===${JSON.stringify(captureURL)} && document.readyState==='complete'`),'capture fixture page again');

        // Destinations: clipboard (private pasteboard), Media Library and card.
        await nativeCommand(app,'capture-panels-close');
        result = await shoot({kind:'visible',destinations:'clipboard'});
        let state = await until(async()=>{const mark=app.text.length;await nativeCommand(app,'capture-state clipboard');return /capture state clipboard (\{.*\})/.exec(app.text.slice(mark))?.[1];},'clipboard state').then(JSON.parse);
        check(result.delivery?.copied && state.png && state.width===result.expected[0] && state.height===result.expected[1],'a capture is copied to the clipboard as a PNG of the expected size');
        const mediaFiles = async dir=>{ const found=[]; for (const entry of await fs.readdir(dir,{withFileTypes:true}).catch(()=>[])) { const full=path.join(dir,entry.name); if (entry.isDirectory()) found.push(...await mediaFiles(full)); else if (entry.name==='media.json') found.push(full); } return found; };
        result = await shoot({kind:'visible',destinations:'media'});
        const mediaPath = await until(async()=>(await mediaFiles(profile))[0],'Media Library file');
        const media = JSON.parse(await fs.readFile(mediaPath,'utf8'));
        check(result.delivery?.media && media.items.some(item=>item.title.startsWith('Capture — ') && item.sourceURL===captureURL),'a capture is kept in the Media Library with the page address');
        result = await shoot({kind:'visible',destinations:'card'});
        state = await until(async()=>{const mark=app.text.length;await nativeCommand(app,'capture-state card');return /capture state card (\{.*\})/.exec(app.text.slice(mark))?.[1];},'card state').then(JSON.parse);
        check(result.delivery?.card && state.shown,'a capture shows its card');
        await nativeCommand(app,'capture-panels-close');
        state = await until(async()=>{const mark=app.text.length;await nativeCommand(app,'capture-state card');return /capture state card (\{.*\})/.exec(app.text.slice(mark))?.[1];},'card closed state').then(JSON.parse);
        check(!state.shown,'closing the card removes it');
        // The sidebar's own action takes all three destinations at once, like the WebKit capture.
        let mark = app.text.length;
        await nativeCommand(app,'ui '+JSON.stringify({operation:'capture',name:'visible'}));
        const viaMenu = await until(()=>/Flare: capture visible expected \d+x\d+ (\{.*\})/.exec(app.text.slice(mark)),'sidebar capture');
        const menuDelivery = JSON.parse(viaMenu[1]);
        check(menuDelivery.ok && menuDelivery.copied && menuDelivery.media && menuDelivery.card,'the sidebar Capture action copies, saves to Media and shows the card');
        await nativeCommand(app,'capture-panels-close');
        mark = app.text.length;
        await nativeCommand(app,'ui '+JSON.stringify({operation:'capture',name:'sideways'}));
        await delay(400);
        check(!/capture visible|capture fullPage|capture overlay/.test(app.text.slice(mark)),'an unknown capture mode is refused by the action checker');

        // Selection overlay: a drag selects a region and captures it; a click selects nothing; Cancel closes it.
        await app.cdp.evaluate(boostSession,'window.scrollTo(0,300);true');
        mark = app.text.length;
        await nativeCommand(app,'capture-overlay');
        const opened = await until(()=>/capture overlay (opened (\d+)x(\d+)|refused|started)/.exec(app.text.slice(mark)),'overlay start');
        check(app.text.slice(mark).includes('capture overlay opened') && !app.text.slice(mark).includes('overlay refused'),'the selection overlay opens over the page');
        mark = app.text.length;
        await nativeCommand(app,'capture-overlay-drag 30 40 32 42');
        await delay(500);
        check(!/capture region/.test(app.text.slice(mark)),'a click-sized drag on the overlay captures nothing');
        mark = app.text.length;
        await nativeCommand(app,'capture-overlay-drag 20 30 140 100');
        const dragged = await until(()=>/capture region expected (\d+)x(\d+) (\{.*\})/.exec(app.text.slice(mark)),'overlay region capture');
        const dragDelivery = JSON.parse(dragged[3]);
        check(+dragged[1]===Math.round(120*dpr) && +dragged[2]===Math.round(70*dpr) && dragDelivery.ok && dragDelivery.copied && dragDelivery.media && dragDelivery.card,'a drag on the overlay captures that region to the clipboard, Media Library and card');
        mark = app.text.length;
        await nativeCommand(app,'capture-overlay-close');
        check(await until(()=>app.text.slice(mark).includes('capture overlay closed'),'overlay closed'),'the overlay is gone once a region was captured');
        await nativeCommand(app,'capture-panels-close');
        mark = app.text.length;
        await nativeCommand(app,'capture-overlay');
        await until(()=>app.text.slice(mark).includes('capture overlay opened'),'overlay reopened');
        mark = app.text.length;
        await nativeCommand(app,'capture-overlay-close');
        check(await until(()=>app.text.slice(mark).includes('capture overlay closed'),'overlay cancelled'),'Cancel closes the overlay without capturing');

        // Blank pages cannot be captured.
        await app.cdp.send('Page.navigate',{url:'about:blank'},boostSession);
        await until(()=>app.cdp.evaluate(boostSession,`location.href==='about:blank'`),'blank page');
        result = await shoot({kind:'visible',destinations:'clipboard'});
        check(result.refused===true,'a blank page cannot be captured');
        await app.cdp.send('Page.navigate',{url:captureURL},boostSession);
        await until(()=>app.cdp.evaluate(boostSession,`location.href===${JSON.stringify(captureURL)} && document.readyState==='complete'`),'capture fixture page for portrait');

        // Portrait: the visible page, framed on the shared canvas, with a changeable background.
        await app.cdp.evaluate(boostSession,'window.scrollTo(0,0);true');
        const view = await facts();
        mark = app.text.length;
        await nativeCommand(app,'capture-portrait');
        check(await until(()=>app.text.slice(mark).includes('portrait panel started'),'portrait start'),'the portrait panel opens for the selected page');
        const expectedHeight = Math.round(1200*view.h/view.w);
        const canvasHeight = Math.max(1600,Math.round(1360*expectedHeight/1200)+240);
        const ready = await until(async()=>{const at=app.text.length;await nativeCommand(app,'capture-state portrait');const found=/capture state portrait (\{.*\})/.exec(app.text.slice(at))?.[1];const parsed=found&&JSON.parse(found);return parsed?.ready?parsed:null;},'portrait ready');
        check(app.text.slice(mark).includes(`portrait capture expected 1200x${expectedHeight}`),'the portrait picture is requested 1200 pixels wide');
        check(ready.width===1600 && Math.abs(ready.height-canvasHeight)<=2,'the portrait is framed on the shared 1600-pixel canvas');
        await nativeCommand(app,'portrait-control hue 0.4');
        state = await until(async()=>{const at=app.text.length;await nativeCommand(app,'capture-state portrait');const found=/capture state portrait (\{.*\})/.exec(app.text.slice(at))?.[1];const parsed=found&&JSON.parse(found);return parsed?.ready?parsed:null;},'portrait recoloured');
        check(state.width===1600,'changing the background keeps the framed picture');
        await nativeCommand(app,'portrait-control copy');
        state = await until(async()=>{const at=app.text.length;await nativeCommand(app,'capture-state clipboard');return /capture state clipboard (\{.*\})/.exec(app.text.slice(at))?.[1];},'portrait clipboard').then(JSON.parse);
        check(state.png && state.width===1600 && Math.abs(state.height-canvasHeight)<=2,'Copy puts the framed portrait on the clipboard');
        await nativeCommand(app,'capture-panels-close');
        state = await until(async()=>{const at=app.text.length;await nativeCommand(app,'capture-state portrait');return /capture state portrait (\{.*\})/.exec(app.text.slice(at))?.[1];},'portrait closed').then(JSON.parse);
        check(!state.ready && state.phase==='none','closing the portrait panel drops its picture');

        // Device emulation: the page really changes, a menu choice replaces it, Off restores everything.
        const original = await facts();
        const emulate = async name=>{
          const at = app.text.length;
          await nativeCommand(app,'emulate '+name);
          check(await until(()=>app.text.slice(at).includes('emulate started'),'emulation start '+name),'the device menu accepts '+name);
          await until(()=>app.text.slice(at).includes(name==='off'?'emulation off':`emulation on`),'emulation applied '+name);
          await until(()=>app.cdp.evaluate(boostSession,`document.readyState==='complete'`),'page after emulation');
          await delay(300);
        };
        const status = async()=>{const at=app.text.length;await nativeCommand(app,'emulation-status');return (await until(()=>/emulation status (\S+)/.exec(app.text.slice(at)),'emulation status'))[1];};
        await emulate('phone');
        let device = await facts();
        check(device.w===390 && device.h===844 && device.dpr===3 && device.ua.includes('iPhone') && await status()==='phone','the phone preset changes the page\'s size, pixel density and browser identity');
        check(await app.cdp.evaluate(boostSession,`matchMedia('(max-width: 400px)').matches && navigator.maxTouchPoints===5 && 'ontouchstart' in window`),'the page\'s own media queries and touch support see a phone');
        result = await shoot({kind:'visible',destinations:'file',path:path.join(captureDir,'phone.png')});
        shot = await picture('phone.png');
        check(result.delivery?.ok && shot.width===1170 && shot.height===2532 && shot.width===result.expected[0] && shot.height===result.expected[1],'a capture while emulating a phone is drawn at the phone\'s size and pixel density');
        await emulate('tablet');
        device = await facts();
        check(device.w===768 && device.h===1024 && device.dpr===2 && device.ua.includes('iPad') && !device.ua.includes('iPhone') && await status()==='tablet','choosing another device replaces the first');
        await emulate('laptop');
        device = await facts();
        check(device.w===1024 && device.h===768 && device.dpr===2 && !device.ua.includes('iPad') && device.ua===original.ua && await status()==='laptop','the small laptop is not a phone: its browser identity stays the browser\'s own');
        await emulate('off');
        device = await facts();
        check(device.w===original.w && device.h===original.h && device.dpr===original.dpr && device.ua===original.ua && await status()==='off','Off restores the page\'s size, pixel density and browser identity');
        mark = app.text.length;
        await nativeCommand(app,'emulate off');
        await until(()=>app.text.slice(mark).includes('emulate started'),'second off');
        check(await status()==='off' && !app.text.slice(mark).includes('emulation failed'),'turning emulation off twice is harmless');
        mark = app.text.length;
        await nativeCommand(app,'emulate responsive');
        check(await until(()=>app.text.slice(mark).includes('emulate refused'),'unknown device refused'),'a preset that is not a device is refused');
        // Closing the page ends its emulation.
        const extraURL = origin+'/capture#emulated';
        const extra = (await layoutCommand(app,'createTab',window,{url:extraURL,title:'Emulated',select:false})).id;
        await nativeCommand(app,'ui '+JSON.stringify({operation:'selectPage',record:extra}));
        const extraTarget = await until(async()=>(await app.cdp.targets()).find(t=>t.type==='page'&&t.url===extraURL),'emulated page target');
        const extraSession = await app.cdp.attach(extraTarget.targetId);
        await until(()=>app.cdp.evaluate(extraSession,`document.readyState==='complete'`),'emulated page loaded');
        mark = app.text.length;
        // The sidebar's own action emulates the page the window shows, which is the one just selected.
        await nativeCommand(app,'ui '+JSON.stringify({operation:'emulateDevice',name:'phone'}));
        const on = await until(()=>/emulation on (\d+) phone/.exec(app.text.slice(mark)),'emulation on second page');
        const extraNative = (await nativeCommand(app,'status'))[0].bindings.find(b=>b.record===extra)?.native;
        check(String(extraNative)===on[1],'the sidebar action emulates the page the window shows');
        check(await until(()=>app.cdp.evaluate(extraSession,`innerWidth===390`),'second page emulated') && await app.cdp.evaluate(boostSession,`innerWidth`)===original.w,'emulation applies to the selected page only');
        await nativeCommand(app,'ui '+JSON.stringify({operation:'closePage',record:extra}));
        check(await until(()=>app.text.slice(mark).includes(`emulation ended ${on[1]}`),'emulation ended with the page'),'closing the page ends its emulation');
        await nativeCommand(app,'ui '+JSON.stringify({operation:'selectPage',record}));
      } finally {
        await nativeCommand(app,'capture-overlay-close').catch(()=>{});
        await nativeCommand(app,'capture-panels-close').catch(()=>{});
        // Emulation ends whatever happened above (a page that is not emulated just says so).
        await nativeCommand(app,'emulate off').catch(()=>{});
        await delay(500);
        await goto(origin+'/').catch(()=>{});
      }
      check((await layoutCommand(app,'snapshot',window)).layout.workspaces.length===2 && (await nativeCommand(app,'status')).length===1,'the capture and emulation checks leave two Spaces and one window');
      // Tab unloading and Auto-Archive, blank windows and the layout
      // side of cross-Space splits(the native panes are checked in Flare's own window). Sweeps are limited to the
      // pages made here, so nothing else in this window is unloaded or archived.
      {
        const one = async()=>(await nativeCommand(app,'status')).find(w=>w.layoutWindow===window);
        const layoutNow = async()=>(await layoutCommand(app,'snapshot',window)).layout;
        const refused = async (operation,fields)=>{ app.child.stdin.write('layout '+JSON.stringify({operation,window,...fields})+'\n'); return until(()=>app.layoutReports.shift(),'layout '+operation); };
        const refusals = ()=>app.text.split('Flare: sidebar action was refused').length;
        const sweep = async (after,advance,records)=>{
          const mark = app.text.length;
          await nativeCommand(app,`sweep-idle ${after} ${advance} ${records.join(',')}`);
          const found = await until(()=>/idle sweep (skipped|unloaded (\d+) archived (\d+))/.exec(app.text.slice(mark)),'idle sweep',20000);
          return found[1]==='skipped' ? null : {unloaded:+found[2],archived:+found[3]};
        };
        const select = async record=>{
          await nativeCommand(app,'ui '+JSON.stringify({operation:'selectWorkspace',workspace:home}));
          await nativeCommand(app,'ui '+JSON.stringify({operation:'selectPage',record}));
          return until(async()=>{const r=await one();return r.selectedPage===record && r.bindings.some(b=>b.record===record && b.native===r.selected) ? r : null;},'page selected');
        };
        // A saved tab of the home Space, loaded and then left in the background.
        const open = async (url,title,space=home)=>{
          const id = (await layoutCommand(app,'createTab',window,{url,title,select:false,target:space})).id;
          if (space!==home) return {id,url};
          await select(id);
          const target = await until(async()=>(await app.cdp.targets()).find(t=>t.type==='page'&&t.url===url),'target '+title);
          const session = await app.cdp.attach(target.targetId);
          await until(()=>app.cdp.evaluate(session,`document.readyState==='complete'`),'loaded '+title);
          return {id,url,session};
        };
        const liveNow = async record=>(await one()).bindings.some(b=>b.record===record);
        const shownAtStart = (await one()).selectedPage;
        const made = [];
        let workProfile = null, blankTarget = null;
        try {
          // Three background pages: one idle, one holding typed text, one playing (silent) audio.
          const idle = await open(origin+'/idle-plain','Idle plain'); made.push(idle.id);
          const edited = await open(origin+'/idle-edited','Idle edited'); made.push(edited.id);
          const playing = await open(origin+'/media','Idle playing'); made.push(playing.id);
          await app.cdp.evaluate(edited.session,`document.getElementById('edit').value='unsaved words';true`);
          await until(()=>app.cdp.evaluate(playing.session,`!!window.__flareMedia`),'media script installed');
          await app.cdp.evaluate(playing.session,`document.getElementById('a').play().then(()=>true)`);
          const playingNative = (await one()).bindings.find(b=>b.record===playing.id).native;
          await until(async()=>(await refused('mediaPlayer',{browsers:[playingNative],visibleBrowsers:[]})).playingBrowsers?.includes(playingNative),'playing reported');
          await select(shownAtStart);
          const all = [idle.id,edited.id,playing.id,shownAtStart];
          let swept = await sweep(3600,0,all);
          check(swept && swept.unloaded===0 && swept.archived===0 && await liveNow(idle.id),'a page that left the screen moments ago stays loaded under Flare\'s one-hour rule');
          swept = await sweep(0,0,all);
          check(swept.unloaded===1 && swept.archived===0,'a sweep with no idle allowance unloads exactly the one idle page');
          check(await until(async()=>!(await liveNow(idle.id)),'idle page closed'),'the idle page\'s browser is closed');
          const kept = (await layoutNow()).workspaces.find(w=>w.id===home).tabs.find(t=>t.id===idle.id);
          check(kept?.url===idle.url && (await layoutNow()).archive.every(a=>a.id!==idle.id),'its record stays in the Space with its address and is not archived');
          const after = await one();
          check(after.selectedPage===shownAtStart && after.bindings.some(b=>b.record===edited.id) && after.bindings.some(b=>b.record===playing.id),'the page on screen, the page with typed text and the playing page stay loaded');
          check(await app.cdp.evaluate(edited.session,`document.getElementById('edit').value`)==='unsaved words' && await app.cdp.evaluate(playing.session,`!document.getElementById('a').paused`),'the typed text is still there and the audio still plays');
          const reloaded = await select(idle.id);
          check(reloaded.bindings.filter(b=>b.record===idle.id).length===1 && await until(async()=>(await app.cdp.targets()).some(t=>t.type==='page'&&t.url===idle.url),'idle page reloaded'),'choosing the unloaded page loads it again in one new browser');
          await select(shownAtStart);

          // Auto-Archive. Flare's own interval (seven days) in the Default profile's Space; a profile's own in its Space.
          swept = await sweep(999999,8*86400,[idle.id,edited.id]);
          check(swept.unloaded===0 && swept.archived===1,'after Flare\'s seven days the idle tab is archived and the tab with typed text is not');
          let now = await layoutNow();
          check(now.archive.find(a=>a.id===idle.id)?.reason==='inactive' && now.workspaces.find(w=>w.id===home).tabs.some(t=>t.id===edited.id),'the archived tab is in the Archive as inactive; the other is still a tab');
          check(await until(async()=>!(await liveNow(idle.id)),'archived page closed') && await liveNow(edited.id),'the archived tab\'s browser closes and the other\'s stays');
          workProfile = (await layoutCommand(app,'createProfile',window,{name:'Work profile'})).id;
          await layoutCommand(app,'assignProfile',window,{id:projects,profile:workProfile});
          await layoutCommand(app,'setSetting',window,{name:'autoArchive',value:'hours12',profile:workProfile});
          const far = await open(origin+'/archive-far','Archive far',projects); made.push(far.id);
          const near = await open(origin+'/archive-near','Archive near'); made.push(near.id);
          await select(shownAtStart);
          swept = await sweep(999999,13*3600,[far.id,near.id]);
          now = await layoutNow();
          check(swept.archived===1 && now.archive.some(a=>a.id===far.id) && now.workspaces.find(w=>w.id===home).tabs.some(t=>t.id===near.id),'after thirteen hours only the tab in the Space whose profile archives after twelve is archived');

          // Layout side: a page of another profile's Space is refused; in the same profile it moves here.
          const guest = await open(origin+'/split-guest','Split guest',projects); made.push(guest.id);
          const before = JSON.stringify((await layoutNow()).workspaces);
          const seen = refusals();
          await nativeCommand(app,'ui '+JSON.stringify({operation:'splitFromSpace',record:guest.id,name:'right'}));
          check(await until(()=>refusals()>seen,'cross-profile split refused') && JSON.stringify((await layoutNow()).workspaces)===before,'a split with a page of another profile\'s Space is refused by the sidebar and moves nothing');
          const denied = await refused('adoptForSplit',{id:guest.id,target:shownAtStart});
          check(denied.ok===false && denied.error.code==='profile' && /another Profile/.test(denied.error.message) && JSON.stringify((await layoutNow()).workspaces)===before,'the layout owner refuses it too, naming the profile, and moves nothing');
          await layoutCommand(app,'assignProfile',window,{id:projects});
          await nativeCommand(app,'ui '+JSON.stringify({operation:'selectWorkspace',workspace:home}));
          const offered = (await refused('palette',{name:'split guest',url:origin+'/'})).palette.filter(item=>item.step.operation==='splitFromSpace');
          check(offered.length===4 && offered[0].title==='Split right: Split guest' && offered.every(item=>item.step.record===guest.id && item.subtitle==='Existing tab • Projects'),'the command bar\'s results offer the other Space\'s page for a split, in four directions, when the text says split');
          const adopted = await layoutCommand(app,'adoptForSplit',window,{id:guest.id,target:shownAtStart});
          now = await layoutNow();
          check(adopted.id===guest.id && now.workspaces.find(w=>w.id===home).tabs.some(t=>t.id===guest.id) && !now.workspaces.find(w=>w.id===projects).tabs.some(t=>t.id===guest.id),'in the same profile the page moves into this Space with its identity');

          // A blank window is a Default-profile window that saves nothing.
          const targetsBefore = new Set((await app.cdp.targets()).map(t=>t.targetId));
          const layoutBefore = JSON.stringify(await layoutNow());
          await nativeCommand(app,'blank-window');
          const blank = await until(async()=>(await nativeCommand(app,'status')).find(w=>w.blank),'blank window');
          check(blank.layoutWindow===null && blank.private===false && blank.profile===null && blank.bindings.length===0 && blank.rows===1,'New Blank Window opens a window with one page and no place in the saved layout');
          blankTarget = await until(async()=>(await app.cdp.targets()).find(t=>t.type==='page'&&!targetsBefore.has(t.targetId)),'blank window page');
          check(blankTarget.browserContextId===app.context,'its page uses the Default profile, not a private session');
          const blankSession = await app.cdp.attach(blankTarget.targetId);
          await app.cdp.send('Page.navigate',{url:origin+'/blank-window-page'},blankSession);
          await until(()=>app.cdp.evaluate(blankSession,`location.pathname==='/blank-window-page' && document.readyState==='complete'`),'blank window page loaded');
          await delay(1200);
          const during = (await nativeCommand(app,'status')).find(w=>w.blank);
          check(during.bindings.length===0 && JSON.stringify(await layoutNow())===layoutBefore,'browsing in it adds no page record and changes nothing saved');
          check((await nativeCommand(app,'status')).filter(w=>w.layoutWindow).length===1 && (await one()).selectedPage===shownAtStart,'the saved window is as it was');
          await app.cdp.send('Target.closeTarget',{targetId:blankTarget.targetId});
          blankTarget = null;
          await until(async()=>(await nativeCommand(app,'status')).length===1,'blank window closed');
          const afterBlank = await layoutNow();
          check(JSON.stringify(afterBlank)===layoutBefore && !JSON.stringify(afterBlank).includes('blank-window-page'),'closing it discards its tab: nothing reaches the layout or the Archive');
          const windowFiles = await fs.readdir(path.join(profile,'FlareLayout')).then(names=>names.filter(n=>/window/i.test(n)),()=>[]);
          check((await Promise.all(windowFiles.map(n=>fs.readFile(path.join(profile,'FlareLayout',n),'utf8').catch(()=>'')))).every(text=>!text.includes('blank-window-page')),'and no window file names it');
        } finally {
          await goto(origin+'/').catch(()=>{});
          if (blankTarget) await app.cdp.send('Target.closeTarget',{targetId:blankTarget.targetId}).catch(()=>{});
          await nativeCommand(app,'capture-panels-close').catch(()=>{});
          await layoutCommand(app,'assignProfile',window,{id:projects}).catch(()=>{});
          if (workProfile) await refused('deleteProfile',{id:workProfile}).catch(()=>{});
          await nativeCommand(app,'ui '+JSON.stringify({operation:'selectWorkspace',workspace:home})).catch(()=>{});
          await nativeCommand(app,'ui '+JSON.stringify({operation:'selectPage',record:shownAtStart})).catch(()=>{});
          for (const record of made) await refused('closeTab',{id:record}).catch(()=>{});
        }
        await until(async()=>{const r=await nativeCommand(app,'status');return r.length===1 && !r[0].bindings.some(b=>made.includes(b.record));},'split pages closed');
        const ended = await layoutNow();
        check(ended.workspaces.length===2 && (await nativeCommand(app,'status')).length===1 && (await one()).selectedPage===shownAtStart && !ended.workspaces.flatMap(w=>w.tabs).some(t=>made.includes(t.id)),
              'these checks leave two Spaces, one window, the page that was shown');
      }
    }
    }
    const peekPage = origin+'/peek-links', away = `http://localhost:${new URL(origin).port}/away`;
    await app.cdp.send('Page.navigate',{url:peekPage},boostSession);
    await until(()=>app.cdp.evaluate(boostSession,`location.href===${JSON.stringify(peekPage)} && document.readyState==='complete'`),'Peek fixture page');
    const peekRecord = await until(async()=>(await layoutCommand(app,'snapshot',window)).layout.workspaces.flatMap(w=>w.tabs).find(t=>t.url===peekPage)?.id,'Peek fixture page saved');
    const tabCount = async()=>(await layoutCommand(app,'snapshot',window)).layout.workspaces.flatMap(w=>w.tabs).length;
    const tabsBeforePeek = await tabCount();
    await click(boostSession,'#away',8);
    check(await until(()=>app.text.includes(`peek loaded ${away}`),'Shift-click Peek'),'a Shift-click opens the link in Peek');
    check(await app.cdp.evaluate(boostSession,`location.href===${JSON.stringify(peekPage)}`) && await tabCount()===tabsBeforePeek,'Peek leaves the page in place and saves no tab');
    await nativeCommand(app,'peek-open-tab');
    check(await until(async()=>(await layoutCommand(app,'snapshot',window)).layout.workspaces.flatMap(w=>w.tabs).some(t=>t.url===away),'Peek promoted'),'Open as Tab saves the Peek page as a tab');
    const peekClosed = async()=>{
      app.text = app.text.replaceAll('peek none','');
      await nativeCommand(app,'peek-status');
      return app.text.includes('peek none');
    };
    check(await until(peekClosed,'Peek closed'),'Open as Tab closes Peek');
    {
      // The sidebar's width and collapse threshold (the WebKit app's rule). The ui action is what the
      // sidebar's edge handle sends when a drag ends. The window ends the check at its original width.
      const sidebarNow = async()=>(await nativeCommand(app,'status'))[0].sidebar;
      const savedWidth = async()=>(await layoutCommand(app,'sidebarWidth',window)).sidebarWidth;
      const startWidth = await sidebarNow();
      await nativeCommand(app,'ui '+JSON.stringify({operation:'setSidebarWidth',width:300}));
      check(await until(async()=>(await sidebarNow())===300 && (await savedWidth())===300,'sidebar 300'),'dragging the sidebar edge to a usable width resizes and saves it');
      await nativeCommand(app,'ui '+JSON.stringify({operation:'setSidebarWidth',width:900}));
      check(await until(async()=>(await sidebarNow())===380 && (await savedWidth())===380,'sidebar 380'),'a drag past the widest width stops at 380 points');
      await nativeCommand(app,'ui '+JSON.stringify({operation:'setSidebarWidth',width:149}));
      check(await until(async()=>(await sidebarNow())===0,'sidebar collapsed'),'a drag that ends below 150 points hides the sidebar');
      check(await savedWidth()===380,'the width kept for when the sidebar returns is the last saved one');
      await nativeCommand(app,'toggle');
      check(await until(async()=>(await sidebarNow())===380,'sidebar restored'),'showing the sidebar again restores its saved width');
      await nativeCommand(app,'ui '+JSON.stringify({operation:'setSidebarWidth',width:startWidth}));
      check(await until(async()=>(await sidebarNow())===startWidth && (await savedWidth())===startWidth,'sidebar original'),'the sidebar returns to the width the window started with');
    }
    {
      // Option-Command-click Quick Window, archiving, and the global shortcut. CDP supplies the
      // click (Option 1 + Command 4); Chrome reads that gesture as a split-view tab (disposition 12), which Flare takes into
      // Quick Window. The shortcut here is the simulated one: it logs and never registers anything system-wide.
      const archive = async()=>(await layoutCommand(app,'snapshot',window)).layout.archive;
      const littleEntries = async url=>(await archive()).filter(a=>a.reason==='quickWindow' && a.url===url);
      const openLittle = async()=>{
        const opened = app.text.split(`quick window loaded ${away}`).length;
        await click(boostSession,'#away',5);
        return until(()=>app.text.split(`quick window loaded ${away}`).length>opened,'Quick Window page loaded');
      };
      check(!app.text.includes('quick window shortcut registered') && app.text.includes('quick window shortcut off'),'the global Quick Window shortcut is off until Flare\'s setting names a key');
      const tabsBefore = await tabCount(), archivedBefore = (await littleEntries(away)).length;
      check(await openLittle(),'an Option-Command-click loads the link in Quick Window');
      await nativeCommand(app,'quick-window-status');
      check(app.text.includes(`quick window open 1 ${away}`),'Quick Window holds the clicked address in its own window');
      check(await app.cdp.evaluate(boostSession,`location.href===${JSON.stringify(peekPage)}`) && await tabCount()===tabsBefore,'the clicked page stays and no tab is added');
      await nativeCommand(app,'quick-window-close');
      check(await until(async()=>(await littleEntries(away)).length===archivedBefore+1,'closed page archived'),'closing a Quick Window keeps its page in the Archive as a Quick Window entry');
      check(app.text.includes(`quick window archived ${away}`) && await tabCount()===tabsBefore,'archiving adds no tab');
      // The page closes after the window is asked to; poll until Quick Window reports none.
      const noneOpen = ()=>until(async()=>{app.text = app.text.replaceAll('quick window none','');await nativeCommand(app,'quick-window-status');await delay(200);return app.text.includes('quick window none');},'no Quick Window');
      check(await noneOpen(),'closing the window leaves none open');
      // Auto-archive: a window due for the chosen interval closes and keeps its page; one not yet due stays.
      const swept = async seconds=>{
        app.text = app.text.replaceAll('quick window swept','');
        await nativeCommand(app,'quick-window-sweep '+seconds);
        return until(()=>/quick window swept (\d+)/.exec(app.text)?.[1],'sweep result').then(Number);
      };
      await layoutCommand(app,'setQuickWindowArchive',window,{name:'minutes30'});
      await openLittle();
      check(await swept(60)===0,'a window used a minute ago is not archived at 30 minutes');
      check(await swept(1801)===1 && await until(async()=>(await littleEntries(away)).length===archivedBefore+2,'unused window archived'),'a window unused past the interval closes and keeps its page');
      await layoutCommand(app,'setQuickWindowArchive',window,{name:'off'});
      await openLittle();
      check(await swept(100000000)===0,'Never keeps Quick Windows open');
      await nativeCommand(app,'quick-window-close');
      await until(async()=>(await littleEntries(away)).length===archivedBefore+3,'third archive');
      await noneOpen();
      await layoutCommand(app,'setQuickWindowArchive',window,{name:'hours12'});
      // The shortcut follows the saved setting and releases when it is switched off.
      await layoutCommand(app,'setQuickWindowShortcut',window,{name:'optionSpace'});
      check(app.text.includes('quick window shortcut registered ⌥Space'),'choosing a shortcut registers it');
      await layoutCommand(app,'setQuickWindowShortcut',window,{name:'off'});
      check(app.text.lastIndexOf('quick window shortcut off')>app.text.lastIndexOf('quick window shortcut registered'),'switching it off releases it');
      // An empty window (File menu, or the shortcut) shows an address field and holds no page to archive.
      await nativeCommand(app,'quick-window-new');
      await nativeCommand(app,'quick-window-status');
      check(await until(()=>app.text.includes('quick window open 1 (empty)'),'empty Quick Window'),'a new Quick Window starts empty');
      await nativeCommand(app,'quick-window-close');
      check(await noneOpen() && (await littleEntries(away)).length===archivedBefore+3,'an empty window archives nothing');
    }
    await layoutCommand(app,'pin',window,{id:peekRecord,url:peekPage});
    app.text = app.text.replaceAll(`peek loaded ${away}`,'');
    await click(boostSession,'#away');
    check(await until(()=>app.text.includes(`peek loaded ${away}`),'automatic Peek'),'a pinned page previews a link that leaves its site');
    check(await app.cdp.evaluate(boostSession,`location.href===${JSON.stringify(peekPage)}`),'the pinned page stays on its own address');
    await nativeCommand(app,'peek-close');
    check(await until(peekClosed,'Peek closed'),'closing Peek releases its page');
    await click(boostSession,'#same');
    check(await until(()=>app.cdp.evaluate(boostSession,`location.pathname==='/same'`),'same-site link'),'a pinned page follows links within its own site');
    // Ask on Page and link summaries are off until switched on.
    await app.cdp.send('Page.navigate',{url:origin+'/ask'},boostSession);
    await until(()=>app.cdp.evaluate(boostSession,`document.readyState==='complete' && location.pathname==='/ask'`),'Ask fixture page');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'selectPage',record:peekRecord}));
    await nativeCommand(app,'ask-page');
    check(app.text.includes('Ask on Page is off') && !app.text.includes('ask window opened'),'Ask on Page stays closed until its Powerup is on');
    await layoutCommand(app,'setPowerup',window,{name:'askPage',select:true});
    await nativeCommand(app,'ask-page');
    check(await until(()=>app.text.includes('ask window opened'),'ask window'),'Ask on Page opens once its Powerup is on');
    const generatedBefore = generateRequests;
    await nativeCommand(app,'ask What is the secret ingredient?');
    check(await until(()=>app.text.includes('ask answered: Fixture answer: the page mentions cardamom.'),'ask answer'),'Ask on Page sends the page text, read without page scripts, to the local model and shows its answer');
    check(generateRequests===generatedBefore+1,'one question makes one model request');
    await nativeCommand(app,'summarize-link https://example.com/');
    check(app.text.includes('link summary refused: Link summaries are off.'),'link summaries stay off until their Powerup is on');
    await layoutCommand(app,'setPowerup',window,{name:'linkSummaries',select:true});
    await nativeCommand(app,'summarize-link '+origin+'/elsewhere');
    check(app.text.includes('link summary refused: That link can\'t be fetched for a summary.'),'a link summary never fetches a loopback address');
    // Shift-hover: the shared hover script asks through CEF's message router; Flare re-checks and refuses loopback.
    const refusedBefore = app.text.split('That link can\'t be fetched').length;
    await app.cdp.send('Page.reload',{},boostSession);
    await until(()=>app.cdp.evaluate(boostSession,`document.readyState==='complete' && !!window.__flareLinkSummary && typeof window.flareQuery==='function'`),'hover script installed');
    check(true,'link summaries install the hover script with the message router in the page');
    const [lx,ly] = await app.cdp.evaluate(boostSession,`(()=>{const r=document.querySelector('#loop').getBoundingClientRect();return [r.x+r.width/2,r.y+r.height/2]})()`);
    await app.cdp.send('Input.dispatchKeyEvent',{type:'rawKeyDown',key:'Shift',code:'ShiftLeft',windowsVirtualKeyCode:16,modifiers:8},boostSession);
    await app.cdp.send('Input.dispatchMouseEvent',{type:'mouseMoved',x:lx,y:ly,modifiers:8},boostSession);
    check(await until(()=>app.text.split('That link can\'t be fetched').length>refusedBefore,'hover request'),'a Shift-hover reaches Flare through the message router and is checked again there');
    // A public link goes the whole way: Flare fetches it without cookies, the model summarizes it, the card shows it.
    await app.cdp.send('Input.dispatchMouseEvent',{type:'mouseMoved',x:1,y:1,modifiers:8},boostSession);
    const [px,py] = await app.cdp.evaluate(boostSession,`(()=>{const a=document.createElement('a');a.id='public';a.href='https://example.com/';a.textContent='Example';a.style='display:block;padding:20px';document.body.append(a);const r=a.getBoundingClientRect();return [r.x+r.width/2,r.y+r.height/2]})()`);
    const modelBefore = generateRequests;
    await app.cdp.send('Input.dispatchMouseEvent',{type:'mouseMoved',x:px,y:py,modifiers:8},boostSession);
    check(await until(()=>app.text.includes('link summary opened https://example.com/'),'public hover summary'),'a Shift-hover over a public link opens Flare\'s summary for it');
    check(await until(()=>app.text.includes('link summary ready: Fixture answer'),'public hover summary ready',30000) && generateRequests===modelBefore+1,'the hovered page is fetched and summarized by the local model with one request');
    await app.cdp.send('Input.dispatchKeyEvent',{type:'keyUp',key:'Shift',code:'ShiftLeft',windowsVirtualKeyCode:16},boostSession);
    // Profiles: a Space given a profile opens in that profile's own window, with its own cookies.
    const workProfile = (await layoutCommand(app,'createProfile',window,{name:'Work'})).id;
    const homeSpace = (await layoutCommand(app,'snapshot',window)).layout.selectedWorkspaceID;
    const workSpace = (await layoutCommand(app,'createWorkspace',window,{name:'Client work'})).id;
    await layoutCommand(app,'selectWorkspace',window,{id:homeSpace});
    await layoutCommand(app,'assignProfile',window,{id:workSpace,profile:workProfile});
    await app.cdp.evaluate(boostSession,`document.cookie='flare-profile=default; path=/'; true`);
    const defaultContext = (await app.cdp.targets()).find(t=>t.targetId===boostTarget.targetId).browserContextId;
    await nativeCommand(app,'ui '+JSON.stringify({operation:'selectWorkspace',workspace:workSpace}));
    const shells = await until(async()=>{const r=await nativeCommand(app,'status');return r.length===2 && r.some(x=>x.profile===workProfile && x.workspace===workSpace) ? r : null;},'profile window');
    check(app.text.includes(`opening a window for profile ${workProfile}`),'selecting a Space of another profile opens a window for that profile');
    const profileShell = shells.find(x=>x.profile===workProfile), defaultShell = shells.find(x=>x.profile===null);
    check(profileShell.workspace===workSpace && defaultShell.workspace===homeSpace,'the profile window shows the Space and the Default window keeps its own');
    const profileTarget = await until(async()=>(await app.cdp.targets()).find(t=>t.type==='page' && t.browserContextId!==defaultContext),'profile page target');
    check(!!profileTarget,'the profile window\'s pages use a separate browser context');
    const profileSession = await app.cdp.attach(profileTarget.targetId);
    await app.cdp.send('Page.navigate',{url:origin+'/'},profileSession);
    await until(()=>app.cdp.evaluate(profileSession,`location.origin===${JSON.stringify(origin)} && document.readyState==='complete'`),'profile page load');
    check(!(await app.cdp.evaluate(profileSession,'document.cookie')).includes('flare-profile=default'),'cookies set in Default are not visible in the profile');
    check((await app.cdp.evaluate(boostSession,'document.cookie')).includes('flare-profile=default'),'the Default window keeps its cookie');
    {
      // A profile's own settings apply through its windows (its request context). Flare's own settings and
      // the Default window are untouched, and the Profile Settings window opens from the menu command.
      const profileFolder = path.join(root,'profile-downloads');
      const set = (name,value)=>layoutCommand(app,'setSetting',window,{name,value,profile:workProfile});
      const smallCount = async ()=>(await fs.readdir(profile+'-downloads')).filter(n=>n.startsWith('flare-small')).length;
      try {
        await fs.mkdir(profileFolder);
        await set('downloadFolder',profileFolder);
        const defaultCount = await smallCount();
        await app.cdp.send('Page.navigate',{url:origin+'/downloads'},profileSession);
        await until(()=>app.cdp.evaluate(profileSession,`!!document.getElementById('small') && document.readyState==='complete'`),'profile downloads page');
        for (const type of ['mousePressed','mouseReleased']) {
          const [x,y] = await app.cdp.evaluate(profileSession,`(()=>{const r=document.getElementById('small').getBoundingClientRect();return [r.x+r.width/2,r.y+r.height/2]})()`);
          await app.cdp.send('Input.dispatchMouseEvent',{type,x,y,button:'left',clickCount:1},profileSession);
        }
        // The test folder switch is authoritative for every window of the process, whatever the profile chose.
        check(await until(async()=>(await smallCount())===defaultCount+1,'profile window download in test folder'),'a download in a profile window lands in the test folder, not the profile\'s own folder');
        check((await fs.readdir(profileFolder)).length===0,'the profile\'s own chosen folder stays empty while the test folder switch is on');
        await set('searchEngine','kagi');
        const typed = (await layoutCommand(app,'resolveAddress',window,{name:'swift concurrency',profile:workProfile})).address;
        const plain = (await layoutCommand(app,'resolveAddress',window,{name:'swift concurrency'})).address;
        const inPrivate = (await layoutCommand(app,'resolveAddress',window,{name:'swift concurrency',profile:workProfile,isPrivate:true})).address;
        check(typed.includes('kagi.com') && !plain.includes('kagi.com') && inPrivate===plain,'the profile\'s search engine applies to its windows; Default and private windows use Flare\'s');
        await set('searchSuggestions','false');
        const info = (await layoutCommand(app,'profileSettings',window,{profile:workProfile})).settingsInfo;
        check(info.own.searchEngine==='kagi' && info.own.downloadFolder===profileFolder && info.effective.searchSuggestions===false && info.flare.searchEngine!=='kagi','the profile\'s choices are read back beside Flare\'s own');
        app.child.stdin.write('show-profile-settings\n');
        const shown = (await until(()=>app.layoutReports.shift(),'profile settings window')).profileSettings;
        check(shown.open && shown.visible && shown.profiles.includes('Work'),'Profile Settings opens from the menu command with the profile listed');
        await nativeCommand(app,'close-profile-settings');
        app.child.stdin.write('profile-settings-state\n');
        check((await until(()=>app.layoutReports.shift(),'profile settings closed')).profileSettings.open===false,'the Profile Settings window closes');
      } finally {
        await nativeCommand(app,'close-profile-settings').catch(()=>{});
        for (const name of ['downloadFolder','searchEngine','searchSuggestions']) await set(name).catch(()=>{});
      }
    }
    {
      // Per-site camera, microphone, notification and location answers. Fake media devices and an
      // injected answer stand in for the person; nothing reaches a macOS camera, microphone, location or notification prompt,
      // and no notification is ever shown (only permission values are read).
      // Native commands act on the front window: bring the Default window's page forward first.
      const front = (await nativeCommand(app,'status')).find(x=>x.profile===null);
      await nativeCommand(app,'focus '+front.selected);
      const site = origin+'/';
      const perm = (operation,fields={})=>layoutCommand(app,operation,window,{url:site,...fields});
      const answer = value=>nativeCommand(app,'permission-answer '+value);
      const media = (session,constraints='{video:true,audio:true}')=>app.cdp.evaluate(session,`navigator.mediaDevices.getUserMedia(${constraints}).then(s=>{s.getTracks().forEach(t=>t.stop());return 'granted'},e=>e.name)`);
      const notification = session=>app.cdp.evaluate(session,'Notification.permission');
      const saved = async()=>(await perm('sitePermissions')).sitePermissions;
      try {
        await answer('deny');
        const logged = app.text.split('permission camera,microphone').length;
        check(await media(boostSession)==='NotAllowedError' && app.text.split('permission camera,microphone').length>logged,'an unanswered camera and microphone request reaches Flare and fails closed');
        await answer('allow');
        check(await media(boostSession)==='granted' && (await saved()).camera==='ask','an answered Allow lets that request use the fake devices and saves nothing');
        await perm('setSitePermission',{name:'camera',value:'block'});
        check(await media(boostSession)==='NotAllowedError' && await media(boostSession,'{video:true}')==='NotAllowedError','a blocked camera is refused even when the person would allow');
        check(await media(boostSession,'{audio:true}')==='granted','a blocked camera leaves the microphone to ask');
        await perm('setSitePermission',{name:'microphone',value:'block'});
        check(await media(boostSession,'{audio:true}')==='NotAllowedError','a blocked microphone is refused');
        await perm('forgetSite');
        check(await media(boostSession)==='granted','forgetting the site lets it ask again');
        check(await app.cdp.evaluate(boostSession,`new Promise(r=>navigator.geolocation.getCurrentPosition(()=>r('granted'),e=>r(e.code),{timeout:5000}))`)===1,'a location request is always refused');
        // Notifications: Chromium's copy follows Flare's answer in both directions, and a profile keeps its own.
        await answer('deny');
        check(await app.cdp.evaluate(boostSession,'Notification.requestPermission()')==='denied' && (await saved()).notifications==='block' && await notification(boostSession)==='denied','a refused notification prompt is saved as Block and the page sees denied');
        await perm('setSitePermission',{name:'notifications',value:'ask'});
        check(await until(async()=>await notification(boostSession)==='default','notification reset'),'choosing Ask puts the page back to default');
        // A new document, as a later visit would be: Chromium asks again once per document.
        await app.cdp.send('Page.reload',{},boostSession);
        await until(()=>app.cdp.evaluate(boostSession,`document.readyState==='complete'`),'reloaded for a new request');
        await answer('allow');
        const asked = await app.cdp.evaluate(boostSession,'Notification.requestPermission()');
        console.log('NOTE notification request answered', asked, JSON.stringify(await saved()), await notification(boostSession));
        check(asked==='granted' && (await saved()).notifications==='allow','an allowed notification prompt is saved as Allow and the page sees granted');
        check(await notification(profileSession)==='default','the profile window does not inherit the Default window\'s Allow');
        await answer('deny');
        await perm('setSitePermission',{name:'notifications',value:'block'});
        check(await until(async()=>await notification(boostSession)==='denied','notification block'),'changing Allow to Block in Flare reaches the page');
        await perm('setSitePermission',{name:'notifications',value:'allow'});
        check(await until(async()=>await notification(boostSession)==='granted','notification allow'),'allowing in Flare lets the page see granted without a prompt');
        await perm('forgetSite');
        check(await until(async()=>await notification(boostSession)==='default','notification forget'),'forgetting the site returns notifications to default');
        // The editor is reachable from the page menu action and shows the page's site.
        await nativeCommand(app,'ui '+JSON.stringify({operation:'showSiteSettings'}));
        app.child.stdin.write('site-settings-state\n');
        const editor = (await until(()=>app.layoutReports.shift(),'site settings window')).siteSettings;
        check(editor.open && editor.visible && editor.origin===origin && editor.camera==='ask' && editor.notifications==='ask','Site Settings opens from the page menu action for the page\'s site');
        await nativeCommand(app,'close-site-settings');
        app.child.stdin.write('site-settings-state\n');
        check((await until(()=>app.layoutReports.shift(),'site settings closed')).siteSettings.open===false,'the Site Settings window closes');
      } finally {
        await answer('deny').catch(()=>{});
        await nativeCommand(app,'close-site-settings').catch(()=>{});
        await perm('forgetSite').catch(()=>{});
        await perm('forgetSite',{profile:workProfile}).catch(()=>{});
      }
    }
    {
      // Translate Page reads the page's text through the router and edits it as data; Translate Selection
      // reads the selection. Apple's translation is replaced by a stand-in ("[fr] " prefix); no system translation or download runs.
      const front = (await nativeCommand(app,'status')).find(x=>x.profile===null);
      await nativeCommand(app,'focus '+front.selected);
      const text = ()=>app.cdp.evaluate(boostSession,`JSON.stringify([...document.querySelectorAll('p')].map(p=>p.textContent).concat([document.getElementById('t').value,document.querySelector('pre').textContent]))`);
      const run = async action=>{ app.child.stdin.write('translation-test '+action+'\n'); return (await until(()=>app.layoutReports.shift(),'translation '+action)).translation; };
      try {
        await app.cdp.send('Page.navigate',{url:origin+'/translate'},boostSession);
        await until(()=>app.cdp.evaluate(boostSession,`location.pathname==='/translate' && document.readyState==='complete'`),'translation page');
        const original = JSON.parse(await text());
        const done = await run('translate');
        check(done.translated && done.message==='Translated 3 text segments.','the page\'s three paragraphs are read and translated');
        const after = JSON.parse(await text());
        check(after.slice(0,3).every((t,i)=>t==='[fr] '+original[i]) && after[3]===original[3] && after[4]===original[4],'paragraph text is replaced while the field and code block keep their text');
        check(await app.cdp.evaluate(boostSession,`window.pwned===0 && !document.querySelector('img')`),'markup-looking page text stays text: nothing ran and no element appeared');
        const twice = await run('translate');
        check(twice.message==='Restore the original before translating again.' && JSON.parse(await text()).join()===after.join(),'a translated page is not translated again');
        const restored = await run('restore');
        check(!restored.translated && JSON.parse(await text()).join()===original.join() && /^Restored 3 text segments/.test(restored.message),'Restore Original puts every paragraph back');
        await app.cdp.evaluate(boostSession,`getSelection().selectAllChildren(document.getElementById('a')); true`);
        app.child.stdin.write('translate-selection-text\n');
        check((await until(()=>app.layoutReports.shift(),'selection text')).selection==='Hello world','Translate Selection reads the selected text');
        await app.cdp.evaluate(boostSession,`getSelection().removeAllRanges(); true`);
        app.child.stdin.write('translate-selection-text\n');
        check((await until(()=>app.layoutReports.shift(),'empty selection')).selection==='','with nothing selected there is nothing to translate');
        app.child.stdin.write('show-translation\n');
        const shownWindow = (await until(()=>app.layoutReports.shift(),'translation window')).translationWindow;
        check(shownWindow.open && shownWindow.visible && shownWindow.title==='Translate fixture','Translate Page opens its window for the page');
        await nativeCommand(app,'close-translation');
        app.child.stdin.write('translation-state\n');
        check((await until(()=>app.layoutReports.shift(),'translation closed')).translationWindow.open===false,'the Translate Page window closes');
      } finally {
        await run('restore').catch(()=>{});
        await nativeCommand(app,'close-translation').catch(()=>{});
        await app.cdp.send('Page.navigate',{url:origin+'/'},boostSession).catch(()=>{});
        await until(()=>app.cdp.evaluate(boostSession,`location.pathname==='/' && document.readyState==='complete'`),'page restored').catch(()=>{});
      }
    }
    {
      // The sidebar's media row for a page that plays while another is on screen. Chromium's own tab mute and
      // Picture in Picture are driven; the fixture plays silence, and it has no video, so a real Picture in Picture window is
      // not opened (only the refusal for audio-only pages is checked).
      const front = (await nativeCommand(app,'status')).find(x=>x.profile===null);
      await nativeCommand(app,'focus '+front.selected);
      const homePage = front.selected, before = front.ids;
      const rows = async()=>{ app.child.stdin.write('media-state\n'); return (await until(()=>app.layoutReports.shift(),'media rows')).mediaRows; };
      const muteRows = async()=>{ app.child.stdin.write('media-state\n'); return (await until(()=>app.layoutReports.shift(),'mute rows')).muteRows.flat(); };
      const action = (operation,id)=>nativeCommand(app,'ui '+JSON.stringify({operation,id}));
      let mediaPage = null, session = null;
      try {
        await nativeCommand(app,'ui '+JSON.stringify({operation:'new'}));
        mediaPage = (await until(async()=>{
          const r=(await nativeCommand(app,'status')).find(x=>x.profile===null);
          const added=r.ids.filter(i=>!before.includes(i));
          return added.length===1 && r.selected===added[0] ? added[0] : null;
        },'media tab'));
        await nativeCommand(app,'ui '+JSON.stringify({operation:'navigate',name:origin+'/media'}));
        const target = await until(async()=>(await app.cdp.targets()).find(t=>t.type==='page' && t.url===origin+'/media'),'media target');
        session = await app.cdp.attach(target.targetId);
        await until(()=>app.cdp.evaluate(session,`document.readyState==='complete' && !!window.__flareMedia`),'media script installed');
        await app.cdp.evaluate(session,`document.getElementById('a').play().then(()=>true)`);
        await until(async()=>(await rows()).length>0 && await app.cdp.evaluate(session,`!document.getElementById('a').paused`),'playing');
        check((await rows()).every(r=>r===null),'media in the page on screen gets no row');
        await action('select',homePage);
        const row = await until(async()=>(await rows()).find(r=>r && r.browser===mediaPage && r.playing),'media row');
        check(row.title==='Media fixture' && row.muted===false && row.hasVideo===false,'a playing page that is not on screen gets the row, with its title and no video control');
        // The tab row of a page that plays audio offers its own mute button, as WebKit's tab rows do.
        check(!!(await until(async()=>(await muteRows()).find(r=>r.id===mediaPage && r.playing && !r.muted),'row mute offered')),'the tab row of a playing page offers a mute button');
        check(!(await muteRows()).some(r=>r.id===homePage),'a page that is not playing and not muted offers none');
        await action('mediaMute',mediaPage);
        check(!!(await until(async()=>(await rows()).find(r=>r && r.browser===mediaPage && r.muted),'muted row')),'Mute uses Chromium\'s own tab mute and the row shows it');
        check(!!(await until(async()=>(await muteRows()).find(r=>r.id===mediaPage && r.muted),'row shows muted')),'the tab row shows the muted speaker through the same tab mute');
        await action('mediaMute',mediaPage);
        check(!!(await until(async()=>(await rows()).find(r=>r && r.browser===mediaPage && !r.muted),'unmuted row')),'Mute again unmutes');
        await action('mediaToggle',mediaPage);
        check(await until(()=>app.cdp.evaluate(session,`document.getElementById('a').paused`),'paused from the row'),'Pause from the row pauses the page\'s media');
        const held = await until(async()=>(await rows()).find(r=>r && r.browser===mediaPage && !r.playing),'held row');
        check(!!held,'the row stays in place while paused from it');
        await action('mediaToggle',mediaPage);
        check(await until(()=>app.cdp.evaluate(session,`!document.getElementById('a').paused`),'playing from the row'),'Play from the row resumes the media');
        await action('mediaPip',mediaPage);
        check(await until(()=>app.text.includes('picture in picture none'),'pip refusal'),'Picture in Picture asks Chrome through DevTools and an audio-only page is refused');
        await action('select',mediaPage);
        check((await rows()).every(r=>r===null),'going to the page removes the row, since it is on screen again');
        await action('select',homePage);
        await action('mediaClose',mediaPage);
        check(await until(()=>app.cdp.evaluate(session,`document.getElementById('a').paused`),'closed row pauses') && (await rows()).every(r=>r===null),'Close Player pauses the media and lets the row go');
      } finally {
        if (session) await app.cdp.evaluate(session,`document.getElementById('a') && document.getElementById('a').pause()`).catch(()=>{});
        if (mediaPage!==null) await action('close',mediaPage).catch(()=>{});
        await action('select',homePage).catch(()=>{});
      }
    }
    // A lasting cookie in the profile must survive restart: the profile is stored on disk, not off the record.
    await app.cdp.evaluate(profileSession,`document.cookie='flare-profile=work; max-age=86400; path=/'; true`);
    await nativeCommand(app,'ui-at '+JSON.stringify({window:profileShell.layoutWindow,action:{operation:'selectWorkspace',workspace:homeSpace}}));
    check(await until(()=>app.text.includes("Space shown in its profile's window"),'handoff back'),'choosing a Default Space in the profile window shows it in the Default window');
    check((await nativeCommand(app,'status')).find(x=>x.profile===workProfile).workspace===workSpace,'the profile window keeps its Space');
    // The sidebar's Profile ▸ New Profile on the Space a window is showing moves it to a new profile's window.
    const sideSpace = (await layoutCommand(app,'createWorkspace',window,{name:'Side project'})).id;
    await nativeCommand(app,'ui-at '+JSON.stringify({window,action:{operation:'createProfile',workspace:sideSpace}}));
    const moved = await until(async()=>{const r=await nativeCommand(app,'status');return r.length===3 && r.some(x=>x.profile && x.profile!==workProfile && x.workspace===sideSpace) ? r : null;},'new profile window');
    const sideProfile = moved.find(x=>x.workspace===sideSpace).profile;
    const profileList = (await layoutCommand(app,'profiles',window)).profiles;
    check(profileList.profiles.some(p=>p.id===sideProfile && p.name==='Profile 3') && profileList.assignments[sideSpace]===sideProfile,'New Profile from the sidebar creates a named profile and gives it the Space');
    check(moved.find(x=>x.layoutWindow===window).workspace===homeSpace,'the Default window moves to one of its own Spaces');
    // Quit with Peek open: its page must close before Chromium shuts down. It stays
    // open while the Site Styles window opens below.
    await app.cdp.send('Page.navigate',{url:peekPage},boostSession);
    await until(()=>app.cdp.evaluate(boostSession,`document.readyState==='complete' && !!document.querySelector('#away')`),'Peek fixture page again');
    app.text = app.text.replaceAll('peek closed','');
    // Open as Tab selected the new page; click the pinned page only once it is the visible one again.
    await nativeCommand(app,'ui '+JSON.stringify({operation:'selectPage',record:peekRecord}));
    await click(boostSession,'#away',8);
    await until(async()=>{await nativeCommand(app,'peek-status');return app.text.includes(`peek open ${away}`);},'Peek open before quit');
    await nativeCommand(app,'show-boosts');
    check(app.text.includes('site styles window opened'),'the Site Styles window opens');
    // Quick Window open at quit: its page goes to the Archive and the shortcut is released.
    await layoutCommand(app,'setQuickWindowShortcut',window,{name:'controlOptionSpace'});
    await click(boostSession,'#away',5);
    await until(()=>app.text.includes(`quick window opened ${away}`),'Quick Window open before quit');
    await stop(app);
    check(app.text.includes('peek closed'),'quitting with Peek open closes it before shutdown');
    check(app.text.lastIndexOf('quick window closed')>app.text.lastIndexOf('quit requested') && app.text.includes(`quick window archived ${away}`),'quitting with Quick Window open archives and closes it before shutdown');
    check(app.text.lastIndexOf('quick window shortcut off')>app.text.lastIndexOf('quick window shortcut registered ⌃⌥Space'),'quitting releases the global shortcut');
    // The profile windows open at quit come back in their own profiles.
    app = await start(profile,false,true);
    check(await until(()=>app.text.includes('quick window shortcut registered ⌃⌥Space'),'saved shortcut registered'),'a saved Quick Window shortcut is registered at launch');
    await layoutCommand(app,'setQuickWindowShortcut',window,{name:'off'});
    const restoredShells = await until(async()=>{const r=await nativeCommand(app,'status');return r.length===3 && r.filter(x=>x.profile).length===2 ? r : null;},'profile windows restored',30000);
    check(new Set(restoredShells.map(x=>x.profile)).size===3 && restoredShells.some(x=>x.profile===workProfile && x.workspace===workSpace),'restart reopens each profile window in its profile, on its Space');
    check(!app.text.includes('Cannot create profile at path'),'Chromium loads each profile from disk rather than off the record');
    const kept = await until(async()=>{
      for (const t of (await app.cdp.targets()).filter(t=>t.type==='page' && t.url.startsWith(origin))) {
        const session = await app.cdp.attach(t.targetId);
        if ((await app.cdp.evaluate(session,'document.cookie').catch(()=>'')).includes('flare-profile=work')) return true;
      }
      return null;
    },'profile cookie after restart',20000).catch(()=>false);
    check(kept,'a profile\'s cookies survive restart');
    // Deleting a profile: refused while its window is open, then its data folder is removed at the next launch.
    const sideFolder = path.join(profile,'FlareProfile-'+sideProfile);
    check(await fs.stat(sideFolder).then(()=>true,()=>false),'a profile keeps its data in its own folder');
    app.child.stdin.write('layout '+JSON.stringify({operation:'deleteProfile',window,id:sideProfile})+'\n');
    check((await until(()=>app.layoutReports.shift(),'refused delete')).error?.code==='profile','a profile with an open window cannot be deleted');
    const sideShell = restoredShells.find(x=>x.profile===sideProfile);
    await nativeCommand(app,'ui-at '+JSON.stringify({window:sideShell.layoutWindow,action:{operation:'closePage',record:sideShell.selectedPage}}));
    await until(async()=>{const r=await nativeCommand(app,'status');return r.length===2 ? r : null;},'profile window closed');
    await layoutCommand(app,'deleteProfile',window,{id:sideProfile});
    await stop(app);
    app = await start(profile,false,true);
    await until(()=>app.text.includes(`removed data of deleted profile ${sideProfile}`),'profile cleanup');
    check(!(await fs.stat(sideFolder).then(()=>true,()=>false)),'a deleted profile\'s data folder is removed at the next launch');
    {
      // A fresh runtime of its own, so no earlier window or profile is in the way.
      const autofillApp = await start(path.join(root,'autofill-profile-ws'),false);
      await until(async()=>{const r=await nativeCommand(autofillApp,'status');return r.length===1 && r[0].layoutWindow ? r : null;},'autofill native window');
      await autofillCase(autofillApp);
      await stop(autofillApp);
    }
    await stop(app);
    console.log(`OK: ${checks} Chromium workspace UI runtime checks`);
  } else if (layoutOnly) {
    const profile = path.join(root,'profile-a');
    let app = await start(profile,false);
    check(app.text.includes('runtime=chrome'),'layout bridge runs inside the actual Chrome runtime');
    await initialLayoutCase(app);
    await stop(app);
    app = await start(profile,false);
    await restoredLayoutCase(app);
    await stop(app);
    app = await start(path.join(root,'profile-b'),false);
    const isolated = (await layoutCommand(app,'openWindow',layoutWindows.a)).layout;
    check(isolated.workspaces.length===1 && isolated.workspaces[0].id!==savedSpace,
      'separate Chromium data roots isolate shared layout documents');
    await stop(app);
    check(logs.every(log=>!log.includes('cache_path is invalid')),'canonical profile paths never fall back to memory');
    console.log(`OK: ${checks} Chromium layout runtime checks`);
  } else {
  const profile = path.join(root,'profile-a');
  let app = await start(profile);
  const cdp = app.cdp;
  check(app.text.includes('runtime=chrome'), 'actual Chrome runtime (not Alloy)');
  if (testLayout) await initialLayoutCase(app);
  if (native) {
    const report = await nativeCommand(app,'status');
    check(report.length===1 && report[0].mounted && report[0].rows===1 && report[0].sidebar===242, 'native sidebar leaves the original Chrome content root mounted');
    check(Math.abs(report[0].content+report[0].sidebar-report[0].window)<1, 'attached sidebar reserves separate width beside Chrome');
  }
  check(await until(()=>cdp.evaluate(app.page, `document.documentElement.dataset.flareExtension==='true'`), 'content script'), 'MV3 content script talks to its background worker');
  const worker = await until(async ()=>(await cdp.targets()).find(t=>t.type==='service_worker'&&t.url===`chrome-extension://${app.fixtureID}/worker.js`), 'extension worker');
  const workerSession = await cdp.attachWorker(worker.targetId);
  check(await cdp.evaluate(workerSession, `chrome.storage.local.set({proof:'retained'}).then(()=>true)`), 'extension storage writes');
  check(await cdp.evaluate(app.page, `fetch('/blocked').then(()=>false,()=>true)`), 'declarative network rule rejects the ad fixture');
  check(blockedHits === 0, 'blocked request never reached the server');
  if (ubOL) await vendorAdBlockCase(app);
  const tabs = await cdp.evaluate(workerSession, `(async()=>{const initial=(await chrome.tabs.query({}))[0];for(let n=0;n<3;n++)await chrome.tabs.create({windowId:initial.windowId,url:${JSON.stringify(origin)}+'/tab'+n});return await chrome.tabs.query({windowId:initial.windowId})})()`);
  check(tabs.length === 4 && new Set(tabs.map(t=>t.windowId)).size===1, 'four native tabs share one Chrome window');
  if (!native && process.argv.includes('--vertical')) {
    await cdp.evaluate(workerSession,`chrome.tabs.update(${tabs[0].id},{active:true})`);
    await cdp.evaluate(workerSession,`chrome.windows.update(${tabs[0].windowId},{focused:true})`);
    await cdp.send('Page.bringToFront',{},app.page);
    await nativeCommand(app,'focus 1');
    check((await nativeCommand(app,'status')).length===0,'single-window vertical layout has no attached sidebar panel');
    await verticalTabCase(app,workerSession,tabs,await cdp.evaluate(app.page,'innerWidth'));
  }
  if (native) {
    const report = await until(async()=>{const r=await nativeCommand(app,'status');return r.length===1 && r[0].rows===4 ? r : null;}, 'four sidebar tabs');
    check(report[0].rows===4, 'sidebar lists all four native Chrome tabs');
    if (native) check(report[0].swiftui===true,'native sidebar hosts the shared Flare SwiftUI components');
    if (native) {
      await fs.rm(path.join(project,'build/chromium/swiftui-sidebar.png'),{force:true});
      await nativeCommand(app,'ui-snapshot '+path.join(project,'build/chromium/swiftui-sidebar.png'));
      check((await fs.stat(path.join(project,'build/chromium/swiftui-sidebar.png'))).size>1000,
        'shared SwiftUI sidebar renders a native snapshot');
      const refused = await nativeCommand(app,'ui '+JSON.stringify({operation:'close',id:2147483647}));
      check(refused[0].rows===4 && app.text.includes('sidebar action was refused'),
        'a stale SwiftUI close action cannot close an unrelated native tab');
    }
    const moved = await cdp.evaluate(workerSession, `chrome.windows.create({tabId:${tabs[3].id}})`);
    await cdp.evaluate(workerSession, `chrome.tabs.update(${tabs[3].id},{active:true})`);
    const movedReport = await until(async()=>{const r=await nativeCommand(app,'status');return r.length===2 && r.map(x=>x.rows).sort().join()==='1,3' ? r : null;}, 'tab moved to new native window');
    check(new Set(movedReport.flatMap(r=>r.ids)).size===4 && movedReport.every(r=>r.owners.every(o=>o.window===r.number)), 'moving a tab between native windows keeps exactly one correct sidebar owner');
    await cdp.evaluate(workerSession, `chrome.tabs.move(${tabs[3].id},{windowId:${tabs[0].windowId},index:-1})`);
    await cdp.evaluate(workerSession, `chrome.tabs.update(${tabs[3].id},{active:true})`);
    check(await until(async()=>{const r=await nativeCommand(app,'status');return r.length===1 && r[0].rows===4;}, 'tab moved back'), 'moving the tab back releases the empty native shell');
    await nativeCommand(app,'ui '+JSON.stringify({operation:'select',id:1}));
    check(await until(()=>cdp.evaluate(workerSession, `chrome.tabs.query({active:true,currentWindow:true}).then(t=>t[0]?.url===${JSON.stringify(origin+'/')})`), 'native tab selection'), 'native sidebar selection activates Chrome tab');
    await nativeCommand(app,'toggle');
    const wide = await nativeCommand(app,'status');
    check(wide[0].sidebar===0 && Math.abs(wide[0].content-wide[0].window)<1, 'hiding sidebar restores Chrome content width');
    await nativeCommand(app,'toggle');
    try {
    const layout = (await nativeCommand(app,'status'))[0];
    await cdp.evaluate(workerSession, `chrome.windows.update(${tabs[0].windowId},{focused:true})`);
    await cdp.send('Page.bringToFront',{},app.page);
    console.log('VIEWPORT_CONTEXT',JSON.stringify({zoom:await cdp.evaluate(workerSession,`chrome.tabs.getZoom(${tabs[0].id})`),frame:layout.content}));
    if (gui) {
      await cdp.evaluate(app.page, `window.flareGUIReady=false;document.addEventListener('pointerdown',e=>{if(e.isTrusted)window.flareGUIReady=true;},{once:true});true`);
      console.log('GUI_READY: click the input in Flare fixture to verify the foreground window');
      check(await until(()=>cdp.evaluate(app.page, 'window.flareGUIReady===true'), 'trusted native fixture click', 600000), 'a trusted native mouse click reaches the fixture');
      console.log('GUI_NEW_TAB_READY: press Command-T in the fixture window');
      const initialIDs = JSON.stringify(tabs.map(tab=>tab.id));
      const keyboardTab = await until(()=>cdp.evaluate(workerSession, `chrome.tabs.query({windowId:${tabs[0].windowId}}).then(r=>r.length===5?r.find(t=>!${initialIDs}.includes(t.id))?.id:null)`), 'native Command-T',600000);
      check(Number.isInteger(keyboardTab), 'Command-T creates one native Chrome tab');
      console.log('GUI_CLOSE_TAB_READY: press Command-W to close the new tab');
      check(await until(()=>cdp.evaluate(workerSession, `chrome.tabs.query({windowId:${tabs[0].windowId}}).then(r=>r.length===4&&!r.some(t=>t.id===${keyboardTab})&&${initialIDs}.every(id=>r.some(t=>t.id===id)))`),'native Command-W',600000), 'Command-W closes the new tab while preserving every original page');
      await cdp.evaluate(workerSession, `chrome.tabs.update(${tabs[0].id},{active:true})`);
    }
    const beforeWidth = await until(async()=>{
      const measured=await cdp.evaluate(app.page,'({width:innerWidth,outer:outerWidth,dpr:devicePixelRatio,visual:visualViewport.width})');
      if(Math.abs(measured.width-layout.content)>=2) throw new Error(JSON.stringify({measured,chromeFrame:layout.content}));
      return measured.width;
    },'full-width viewport after sidebar settles');
    const split = await cdp.evaluate(workerSession, `chrome.tabs.createSplit([${tabs[0].id},${tabs[1].id}])`);
    check(Number.isInteger(split) && split>=0, 'two existing Chrome tabs join a native split without replacement');
    check(await cdp.evaluate(workerSession, `chrome.tabs.query({splitViewId:${split}}).then(t=>t.length===2&&t.every(x=>x.windowId===${tabs[0].windowId}))`), 'native split preserves extension tab and window identities');
    await cdp.evaluate(workerSession, `chrome.tabs.update(${tabs[0].id},{active:true})`);
    check(await until(async()=>{
      const width=await cdp.evaluate(app.page,'innerWidth');
      if(width>=beforeWidth*0.65) throw new Error(`actual width ${width}, full width ${beforeWidth}`);
      return width>100;
    }, 'split viewport resize'), 'native split resizes the actual page viewport');
    await cdp.evaluate(app.page, 'window.flareSplitProof=42');
    await cdp.evaluate(workerSession, `chrome.tabs.unsplit(${split})`);
    check(await until(()=>cdp.evaluate(app.page, `innerWidth>=${beforeWidth}*0.95&&window.flareSplitProof===42`), 'unsplit viewport restore'), 'unsplitting preserves the same live page without reload');
    if (process.argv.includes('--vertical')) await verticalTabCase(app,workerSession,tabs,beforeWidth);
    } catch (error) {
      interruption.signal.throwIfAborted();
      // Keep the layout gate red while checking independent browser paths.
      // A successful download or popup must never mask this failure.
      failures.push(error);
      console.error('FAIL native viewport/split lifecycle:',error.message);
    }
  }
  await cdp.evaluate(workerSession, `chrome.windows.update(${tabs[0].windowId},{focused:true})`);
  const popup = await cdp.evaluate(workerSession, `chrome.action.openPopup({windowId:${tabs[0].windowId}}).then(()=>true)`);
  check(popup, 'extension action popup opens');
  const popupTarget = await until(async ()=>(await cdp.targets()).find(t=>t.url.endsWith('/popup.html')), 'popup target');
  const popupSession = await cdp.attach(popupTarget.targetId);
  check(await until(()=>cdp.evaluate(popupSession, `document.title==='Flare popup verified'`), 'popup messaging'), 'action popup talks to the background worker');
  if (native) {
    const nativeBefore = (await nativeCommand(app,'status'))[0].ids;
    await nativeCommand(app,'ui '+JSON.stringify({operation:'new'}));
    check(await until(()=>cdp.evaluate(workerSession, `chrome.tabs.query({windowId:${tabs[0].windowId}}).then(t=>t.length===5)`), 'native new tab'), 'native New Tab creates a real Chrome tab in the same window');
    const originalIDs = JSON.stringify(tabs.map(tab=>tab.id));
    const added = await cdp.evaluate(workerSession, `chrome.tabs.query({windowId:${tabs[0].windowId}}).then(t=>t.find(x=>!${originalIDs}.includes(x.id)).id)`);
    const registered = await until(async()=>{const r=await nativeCommand(app,'status'); return r[0]?.rows===5 ? r[0] : null;}, 'new tab registered');
    if (native) {
      const created = registered.ids.filter(id=>!nativeBefore.includes(id));
      check(created.length===1,'one SwiftUI New Tab action creates exactly one native browser identity');
      // Chrome extension tab IDs and CEF browser IDs occupy different roles.
      // Send the identity emitted by the sidebar, then verify Chrome's result.
      console.log('NATIVE_TAB_IDENTITY',JSON.stringify({native:created[0],extension:added}));
      await nativeCommand(app,'ui '+JSON.stringify({operation:'close',id:created[0]}));
    }
    check(await until(()=>cdp.evaluate(workerSession, `chrome.tabs.query({windowId:${tabs[0].windowId}}).then(t=>t.length===4&&!t.some(x=>x.id===${added})&&${originalIDs}.every(id=>t.some(x=>x.id===id)))`), 'native close tab'), 'native Close Tab removes the newly active tab and preserves every original tab');
  }
  await cdp.evaluate(app.page, `localStorage.setItem('flare-proof','profile-a'); document.cookie='flareProof=a;Max-Age=3600;SameSite=Lax'; true`);
  if (native) {
    const downloads = path.join(root,'downloads');
    await fs.mkdir(downloads);
    await cdp.send('Browser.setDownloadBehavior',{behavior:'allow',downloadPath:downloads});
    await cdp.send('Page.navigate',{url:origin+'/download'},app.page);
    check(await until(()=>fs.readFile(path.join(downloads,'flare-fixture.txt'),'utf8').then(s=>s==='Flare download fixture'), 'download'), 'Chromium writes the complete downloaded file to the test destination');
    check(await until(()=>cdp.evaluate(workerSession, `chrome.downloads.search({filenameRegex:'flare-fixture'}).then(r=>r.some(x=>x.state==='complete'))`), 'extension download record'), 'extension Downloads API observes the completed download');
    for (let attempt=0;attempt<2;attempt++) {
      await nativeCommand(app,'ui '+JSON.stringify({operation:'command',command:'IDC_NEW_INCOGNITO_WINDOW'}));
      const target = await until(async()=>(await cdp.targets()).find(t=>t.type==='page'&&t.browserContextId!==app.context),'private Chrome window');
      const session = await cdp.attach(target.targetId);
      await cdp.send('Page.navigate',{url:origin+'/private'},session);
      await until(()=>cdp.evaluate(session, `document.readyState==='complete'`),'private page load');
      if (native) {
        const privateUI = await until(async()=>{const r=await nativeCommand(app,'status');return r.length===2 ? r : null;},'private SwiftUI sidebar');
        check(privateUI.filter(w=>w.private).length===1 && privateUI.every(w=>w.swiftui),
          'shared SwiftUI sidebar identifies the private window from its native context');
        check(privateUI.filter(w=>w.private).every(w=>w.layoutWindow===null && w.bindings.length===0),
          'private windows never register shared Space selections or saved-page bindings');
      }
      check(await cdp.evaluate(session, `localStorage.getItem('flare-proof')===null&&!document.cookie.includes('flareProof=')&&localStorage.getItem('private-only')===null`), attempt===0 ? 'native private window cannot see normal profile storage' : 'closing the last private window discards private storage');
      check(await cdp.evaluate(session, `document.documentElement.dataset.flareExtension===undefined`), 'extensions are not enabled in private windows by default');
      await cdp.evaluate(session, `localStorage.setItem('private-only','temporary');true`);
      await cdp.send('Target.closeTarget',{targetId:target.targetId});
      await until(async()=>{const r=await nativeCommand(app,'status');return r.length===1;},'private native shell release');
    }
    check(await cdp.evaluate(app.page, `localStorage.getItem('flare-proof')==='profile-a'`), 'private window closure preserves the normal live page');
    // The default CEF client must own Chrome-created private windows too.
    // Closing the last normal window must not end the process underneath one.
    await nativeCommand(app,'ui '+JSON.stringify({operation:'command',command:'IDC_NEW_INCOGNITO_WINDOW'}));
    const remaining = await until(async()=>(await cdp.targets()).find(t=>t.type==='page'&&t.browserContextId!==app.context),'remaining private window');
    const remainingSession = await cdp.attach(remaining.targetId);
    await cdp.send('Page.navigate',{url:origin+'/private-last'},remainingSession);
    await until(()=>cdp.evaluate(remainingSession,`document.readyState==='complete'`),'remaining private document');
    await cdp.evaluate(workerSession, `chrome.windows.remove(${tabs[0].windowId})`);
    check(app.child.exitCode===null && await cdp.evaluate(remainingSession,`location.pathname==='/private-last'`), 'closing the last normal window keeps the private browser alive');
    await cdp.send('Target.closeTarget',{targetId:remaining.targetId});
  }
  await stop(app);
  // CDP loadUnpacked has command-line-load semantics. Reload the SAME unpacked
  // fixture explicitly; this checks retained extension data, not persistent UI
  // installation or Web Store installation, which need separate acceptance.
  app = await start(profile);
  check(await until(()=>app.cdp.evaluate(app.page, `document.documentElement.dataset.flareExtension==='true'`), 'reloaded extension'), 'same unpacked extension works after runtime restart');
  const retainedWorker = await until(async ()=>(await app.cdp.targets()).find(t=>t.type==='service_worker'&&t.url===`chrome-extension://${app.fixtureID}/worker.js`), 'restarted worker');
  const retainedSession = await app.cdp.attachWorker(retainedWorker.targetId);
  check(await app.cdp.evaluate(retainedSession, `chrome.storage.local.get('proof').then(v=>v.proof==='retained')`), 'extension data survives restart');
  check(await app.cdp.evaluate(app.page, `localStorage.getItem('flare-proof')==='profile-a'&&document.cookie.includes('flareProof=a')`), 'site cookies and storage survive restart');
  if (testLayout) {
    await restoredLayoutCase(app);
  }
  await stop(app);
  app = await start(path.join(root,'profile-b'), false);
  await until(()=>app.cdp.evaluate(app.page, `document.readyState==='complete'`), 'second profile load');
  check(await app.cdp.evaluate(app.page, `localStorage.getItem('flare-proof')===null&&!document.cookie.includes('flareProof=')`), 'separate data root isolates site storage');
  check(!(await app.cdp.targets()).some(t=>t.url.startsWith('chrome-extension://')), 'separate data root has no other profile extension');
  if (testLayout) {
    const isolated = (await layoutCommand(app,'openWindow',layoutWindows.a)).layout;
    check(isolated.workspaces.length===1 && isolated.workspaces[0].id!==savedSpace,
      'separate Chromium data roots isolate shared layout documents');
  }
  if (process.argv.includes('--menu-quit')) {
    await app.cdp.send('Target.createTarget', {url:'chrome://settings/appearance'});
    await app.cdp.send('Target.createTarget', {url:'chrome://newtab/'});
    check((await app.cdp.targets()).filter(t=>t.type==='page').length===3,
      'quit regression includes Settings and an omnibox-focused new tab');
  }
  if (gui) {
    console.log('GUI_QUIT_READY: press Command-Q in the final fixture window');
    await until(()=>app.text.includes('quit requested'), 'native Quit command delivery',600000);
    let timer;
    const quit = await Promise.race([app.exit,new Promise(resolve=>{timer=setTimeout(()=>resolve(null),15000);})]);
    clearTimeout(timer);
    check(quit?.[0]===0 && app.text.includes('shutdown complete'), 'Command-Q closes the browser and completes Chromium shutdown');
  }
  await stop(app);
  check(logs.every(log=>!log.includes('cache_path is invalid')), 'canonical profile paths never fall back to memory');
  if (failures.length) throw new AggregateError(failures, `${failures.length} Chromium workflow failed; ${checks} other checks passed`);
  console.log(`OK: ${checks} Chromium runtime checks`);
  }
} finally {
  if (running) {
    running.child.kill('SIGTERM');
    let timer;
    const closed = await Promise.race([running.exit,new Promise(resolve=>{timer=setTimeout(()=>resolve(null),15000);})]);
    clearTimeout(timer);
    if (!closed) { running.child.kill('SIGKILL'); await running.exit; }
    running.cdp?.close(); logs.push(running.text);
  }
  process.removeListener('SIGINT',interrupt);
  process.removeListener('SIGTERM',interrupt);
  server.closeAllConnections(); await new Promise(resolve=>server.close(resolve));
  await fs.mkdir(path.join(project,'build/chromium'),{recursive:true});
  await fs.writeFile(path.join(project,`build/chromium/${viewsOnly?'views-raw':archiveOnly?'archive-raw':managerOnly?'manager-raw':transferOnly?'transfer-raw':closeOnly?'close-raw':workspaceOnly?'workspace-raw':'smoke-runtime'}.log`),logs.join('\n--- restart ---\n'));
  await fs.rm(root,{recursive:true,force:true});
}
