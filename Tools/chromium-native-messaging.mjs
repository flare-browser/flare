// Standalone, real-runtime native messaging acceptance. All host registrations,
// extensions, and browser data belong to this run's temporary HOME and profile.
import assert from 'node:assert/strict';
import {spawn, spawnSync} from 'node:child_process';
import {once} from 'node:events';
import {generateKeyPairSync, createHash} from 'node:crypto';
import fs from 'node:fs/promises';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import {fileURLToPath} from 'node:url';

const project = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const binary = path.join(process.env.FLARE_CHROMIUM_BUILD_DIR || path.join(project,'build/chromium'), 'Release/FlareChromium.app/Contents/MacOS/FlareChromium');
await fs.access(binary);
const root = await fs.mkdtemp(path.join(os.tmpdir(),'flare-native-messaging-'));
const home = path.join(root,'home'), profile = path.join(root,'profile'), log = path.join(root,'host.log');
const hostName = 'org.flare.fixture';
let child, socket, exit, output='';
const pending = new Map(); let next = 0;
const delay = ms => new Promise(resolve => setTimeout(resolve,ms));
async function until(fn,label,timeout=15000) {
  const deadline=Date.now()+timeout; let last;
  while(Date.now()<deadline) { try { const v=await fn(); if(v) return v; } catch(e) { last=e; } await delay(100); }
  throw new Error(`Timed out: ${label}${last ? ': '+last.message : ''}`);
}
function send(method,params={},sessionId) {
  const id=++next;
  return new Promise((resolve,reject)=>{
    const timer=setTimeout(()=>{pending.delete(id);reject(new Error('CDP timeout: '+method));},10000);
    pending.set(id,{resolve,reject,timer}); socket.send(JSON.stringify({id,method,params,sessionId}));
  });
}
async function evaluate(sessionId,expression) {
  const r=await send('Runtime.evaluate',{expression,awaitPromise:true,returnByValue:true},sessionId);
  if(r.exceptionDetails) throw new Error(JSON.stringify(r.exceptionDetails));
  return r.result.value;
}
function extensionIdentity() {
  const {publicKey}=generateKeyPairSync('rsa',{modulusLength:2048});
  const key=publicKey.export({type:'spki',format:'der'});
  const id=[...createHash('sha256').update(key).digest().subarray(0,16)].flatMap(b=>[b>>4,b&15]).map(n=>String.fromCharCode(97+n)).join('');
  return {key:key.toString('base64'),id};
}
async function makeExtension(name) {
  const dir=path.join(root,name), identity=extensionIdentity(); await fs.mkdir(dir);
  await fs.writeFile(path.join(dir,'manifest.json'),JSON.stringify({manifest_version:3,name,version:'1.0',key:identity.key,permissions:['nativeMessaging'],background:{service_worker:'worker.js'}}));
  await fs.writeFile(path.join(dir,'worker.js'),'self.ready = true;');
  return {...identity,dir};
}
async function hostEvents() { return (await fs.readFile(log,'utf8').catch(()=>'' )).split('\n').filter(Boolean).map(JSON.parse); }
try {
  const allowed=await makeExtension('allowed'), denied=await makeExtension('denied');
  // Chromium resolves per-user host manifests under its user data root.
  // Register after startup so Flare can first claim its empty data root.
  const hosts=path.join(profile,'NativeMessagingHosts');
  const host=path.join(root,'host');
  // Build and ad hoc-sign a native host inside the owned fixture. This avoids
  // attributing interpreter or shell launch failures to Chromium's protocol.
  for (const [command,args] of [['clang',[path.join(project,'Tools/fixtures/native-messaging-host.c'),'-o',host]],['codesign',['--force','--sign','-',host]]]) {
    const result=spawnSync(command,args,{encoding:'utf8'});
    if(result.status!==0) throw new Error(`${command} failed: ${result.stderr}`);
  }
  const manifest={name:hostName,description:'Flare isolated native messaging fixture',path:host,type:'stdio',allowed_origins:[`chrome-extension://${allowed.id}/`]};
  const reserve=net.createServer(); await new Promise(resolve=>reserve.listen(0,'127.0.0.1',resolve)); const port=reserve.address().port; await new Promise(resolve=>reserve.close(resolve));
  child=spawn(binary,[`--flare-data-root=${profile}`,'--flare-url=about:blank',`--remote-debugging-port=${port}`,'--use-mock-keychain','--no-first-run','--enable-unsafe-extension-debugging','--flare-no-tabbed-views'],{env:{...process.env,HOME:home},stdio:['ignore','pipe','pipe']});
  child.stdout.on('data',c=>output+=c); child.stderr.on('data',c=>output+=c); exit=once(child,'exit');
  const info=await until(async()=>{if(child.exitCode!==null) throw new Error('Browser exited: '+output); return (await fetch(`http://127.0.0.1:${port}/json/version`)).json();},'browser debugger');
  socket=new WebSocket(info.webSocketDebuggerUrl); await Promise.race([once(socket,'open'),once(socket,'error').then(()=>{throw new Error('WebSocket error');})]);
  socket.addEventListener('message',({data})=>{const r=JSON.parse(data), p=pending.get(r.id);if(!p)return;pending.delete(r.id);clearTimeout(p.timer);r.error?p.reject(new Error(JSON.stringify(r.error))):p.resolve(r.result);});
  assert.match(output,/runtime=chrome/);
  await fs.mkdir(hosts,{recursive:true});
  await fs.writeFile(path.join(hosts,hostName+'.json'),JSON.stringify(manifest));
  async function load(ext) {
    const loaded=await send('Extensions.loadUnpacked',{path:ext.dir}); assert.equal(loaded.id,ext.id);
    const worker=await until(async()=>(await send('Target.getTargets')).targetInfos.find(t=>t.type==='service_worker'&&t.url===`chrome-extension://${ext.id}/worker.js`),'extension worker');
    const session=(await send('Target.attachToTarget',{targetId:worker.targetId,flatten:true})).sessionId;
    // Target discovery precedes extension execution-context initialization.
    // Wait for this exact extension's bindings, rather than evaluating in the
    // worker's provisional context or adding a timing-dependent delay.
    await until(()=>evaluate(session,`typeof chrome!=='undefined' && chrome.runtime?.id===${JSON.stringify(ext.id)} && self.ready===true`),'extension worker bindings');
    return session;
  }
  const good=await load(allowed), bad=await load(denied);
  const api=await evaluate(good,`({send:typeof chrome.runtime.sendNativeMessage,connect:typeof chrome.runtime.connectNative})`);
  assert.deepEqual(api,{send:'function',connect:'function'},'native messaging APIs must exist');
  const request=(session,host)=>evaluate(session,`new Promise(resolve=>chrome.runtime.sendNativeMessage(${JSON.stringify(host)},{value:'hello'},response=>resolve({response,error:chrome.runtime.lastError?.message})))`);
  const reply=await request(good,hostName); assert.deepEqual(reply.response?.echo,{value:'hello'},JSON.stringify(reply));
  console.log('PASS allowed extension sendNativeMessage returns framed host response');
  const unregistered=await request(good,'org.flare.unregistered'); assert.ok(unregistered.error && !unregistered.response,JSON.stringify(unregistered));
  const refused=await request(bad,hostName); assert.ok(refused.error && !refused.response,JSON.stringify(refused));
  assert.equal((await hostEvents()).filter(e=>e.event==='start').length,1,'refused requests must not start host');
  console.log('PASS unregistered host and unauthorized extension are refused without launching host');
  const connected=await evaluate(good,`new Promise(resolve=>{const p=chrome.runtime.connectNative(${JSON.stringify(hostName)});p.onMessage.addListener(m=>{p.disconnect();resolve({message:m})});p.onDisconnect.addListener(()=>resolve({error:chrome.runtime.lastError?.message}));p.postMessage({value:'port'});})`);
  assert.deepEqual(connected.message?.echo,{value:'port'},JSON.stringify(connected));
  console.log('PASS connectNative exchanges a framed message');
  await until(async()=>{const events=await hostEvents();return events.filter(e=>e.event==='start').length===2 && events.filter(e=>e.event==='end').length===2;},'host processes reach EOF');
  const events=await hostEvents();
  assert.ok(events.filter(e=>e.event==='start').every(e=>e.argv[0]===`chrome-extension://${allowed.id}/`),'host receives authorized extension origin');
  await until(()=>events.filter(e=>e.event==='start').every(e=>{try {process.kill(e.pid,0);return false;} catch(error) {return error.code==='ESRCH';}}),'host process exit');
  console.log('PASS host processes exit on one-shot completion and port disconnect');
} catch (error) {
  console.error('Browser output:',output);
  console.error('Host events:',await hostEvents());
  throw error;
} finally {
  socket?.close();
  if(child && child.exitCode===null) {child.kill('SIGTERM'); const done=await Promise.race([exit,delay(15000).then(()=>null)]); if(!done){child.kill('SIGKILL');await exit;}}
  await fs.rm(root,{recursive:true,force:true});
}
