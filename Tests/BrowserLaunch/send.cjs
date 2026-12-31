// Use the shipping serializer with a mock WebExtension runtime. The native
// messaging frame goes to the real compiled test host. No Chrome profile needed.
const {spawnSync} = require('node:child_process');
const assert = require('node:assert/strict');
const [hostPath, url, title='', mime='', page='https://example.org/watch?private=ignored'] = process.argv.slice(2);
globalThis.chrome = {runtime:{sendNativeMessage: async (host,packet)=>{
  assert.equal(host,'net.tidefetch.bridge');
  assert.equal(packet.action,'quick');
  assert.equal(new URL(packet.uri).searchParams.get('title'),title || null);
  const payload=Buffer.from(JSON.stringify(packet));
  const length=Buffer.alloc(4);
  length.writeUInt32LE(payload.length);
  const child=spawnSync(hostPath,[],{input:Buffer.concat([length,payload]),timeout:18000});
  assert.equal(child.status,0,child.stderr?.toString());
  assert.equal(child.stdout.readUInt32LE(),child.stdout.length-4);
  return JSON.parse(child.stdout.subarray(4).toString());
}}};
require('../../Extension/Chromium/core.js');
const item = TF.resource(url,{mime});
TF.deliver([TF.namedMedia(item,page,title)],page,true)
  .then(r=>assert.ok(r.quick && r.ok,JSON.stringify(r))).catch(e=>{console.error(e);process.exitCode=1;});
