// Verify the test host's real stdio framing independently of CEF.
import assert from 'node:assert/strict';
import {spawn, spawnSync} from 'node:child_process';
import {once} from 'node:events';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
const root=await fs.mkdtemp(path.join(os.tmpdir(),'flare-host-protocol-'));
try {
  const log=path.join(root,'host.log'), host=path.join(root,'host');
  const source=fileURLToPath(new URL('./native-messaging-host.c',import.meta.url));
  const compiled=spawnSync('clang',[source,'-o',host],{encoding:'utf8'}); assert.equal(compiled.status,0,compiled.stderr);
  const child=spawn(host,['chrome-extension://fixture/'],{stdio:['pipe','pipe','pipe']});
  const chunks=[]; child.stdout.on('data',chunk=>chunks.push(chunk));
  const frame=value=>{const body=Buffer.from(JSON.stringify(value)), header=Buffer.alloc(4);if(os.endianness()==='LE')header.writeUInt32LE(body.length);else header.writeUInt32BE(body.length);return Buffer.concat([header,body]);};
  const first=frame({text:'é'}), second=frame({n:2});
  child.stdin.write(first.subarray(0,2)); child.stdin.write(Buffer.concat([first.subarray(2),second])); child.stdin.end();
  assert.equal((await once(child,'exit'))[0],0);
  let output=Buffer.concat(chunks); const messages=[];
  while(output.length){assert.ok(output.length>=4);const size=os.endianness()==='LE'?output.readUInt32LE():output.readUInt32BE();assert.ok(output.length>=size+4);messages.push(JSON.parse(output.subarray(4,size+4)));output=output.subarray(size+4);}
  assert.deepEqual(messages.map(m=>m.echo),[{text:'é'},{n:2}]);
  const events=(await fs.readFile(log,'utf8')).trim().split('\n').map(JSON.parse);
  assert.deepEqual(events.map(e=>e.event),['start','end']);
  assert.ok(events.every(e=>e.argv[0]==='chrome-extension://fixture/'));
  console.log('PASS native host handles split and coalesced UTF-8 frames and EOF');
} finally { await fs.rm(root,{recursive:true,force:true}); }
