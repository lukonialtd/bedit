import assert from 'node:assert/strict';
import { chmodSync, mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { StdioIntegration } from '../../protocol';

function agent(body: string): string {
  const root = mkdtempSync(join(tmpdir(), 'bedit-protocol-')); const path = join(root, 'agent');
  writeFileSync(path, `#!/usr/bin/env node\n${body}`); chmodSync(path, 0o700); return path;
}

test('incompatible capability response fails closed', async () => {
  const path = agent(`const r=require('node:readline').createInterface({input:process.stdin});r.on('line',l=>{const q=JSON.parse(l);const result=q.method==='hello'?{version:1,bedit_version:'0.1.1'}:{remote_files:true,save_as_overwrite:false,prepare_save:false};console.log(JSON.stringify({v:1,id:q.id,ok:true,result}))});`);
  await assert.rejects(StdioIntegration.start(path), /unsafe IDE-1 capabilities/);
});

test('process crash rejects an in-flight request and permits explicit restart', async () => {
  const body = `let n=0;const r=require('node:readline').createInterface({input:process.stdin});r.on('line',l=>{const q=JSON.parse(l);n++;if(n===3)process.exit(7);const result=q.method==='hello'?{version:1,bedit_version:'0.1.1'}:{remote_files:false,save_as_overwrite:true,prepare_save:true};console.log(JSON.stringify({v:1,id:q.id,ok:true,result}))});`;
  const first = await StdioIntegration.start(agent(body));
  await assert.rejects(first.request('health'), /exited/);
  const second = await StdioIntegration.start(agent(body));
  assert.equal(second.protocolVersion, 1); assert.equal(second.beditVersion, '0.1.1'); second.dispose();
});
