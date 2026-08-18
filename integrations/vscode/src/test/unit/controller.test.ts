import assert from 'node:assert/strict';
import test from 'node:test';
import { ProtectionController, ProtectionState } from '../../controller';
import { Integration, ProtocolResult } from '../../protocol';

class FakeIntegration implements Integration {
  calls: Array<{ method: string; params: ProtocolResult }> = [];
  fail = false;
  request(method: string, params: ProtocolResult = {}): Promise<ProtocolResult> {
    this.calls.push({ method, params });
    if (this.fail) return Promise.reject(new Error('crashed'));
    return Promise.resolve(method === 'successful_save' ? { created: true, revision: this.calls.length } : {});
  }
  dispose(): void {}
}
class Sink {
  states: Array<[ProtectionState, string]> = [];
  failures: string[] = [];
  status(state: ProtectionState, detail: string): void { this.states.push([state, detail]); }
  failure(message: string): void { this.failures.push(message); }
}
const file = (path: string, key: object = {}) => ({ scheme: 'file', path, key });
const local = { trusted: true, remote: false, web: false };

test('open and dirty do not save; changed, repeated, no-op and autosave share one boundary', async () => {
  const api = new FakeIntegration(); const sink = new Sink(); const c = new ProtectionController(api, local, sink);
  await c.opened(file('/tmp/a')); c.changed(file('/tmp/a'));
  assert.deepEqual(api.calls.map(call => call.method), ['track_existing']);
  await c.saved(file('/tmp/a')); await c.saved(file('/tmp/a')); await c.saved(file('/tmp/a'));
  assert.deepEqual(api.calls.map(call => call.method), ['track_existing', 'successful_save', 'successful_save', 'successful_save']);
  assert.equal(new Set(api.calls.slice(1).map(call => call.params.save_id)).size, 3);
});

test('Save All publishes independently for multiple tracked files', async () => {
  const api = new FakeIntegration(); const c = new ProtectionController(api, local, new Sink());
  await c.opened(file('/tmp/a')); await c.opened(file('/tmp/b'));
  await Promise.all([c.saved(file('/tmp/a')), c.saved(file('/tmp/b'))]);
  assert.deepEqual(api.calls.filter(call => call.method === 'successful_save').map(call => call.params.path).sort(), ['/tmp/a', '/tmp/b']);
});

test('new first save requires pre-create empty-preimage registration', async () => {
  const api = new FakeIntegration(); const sink = new Sink(); const key = {}; const c = new ProtectionController(api, local, sink);
  c.willSave({ scheme: 'untitled', path: '', key });
  await c.willCreate(['/tmp/new']);
  await c.saved(file('/tmp/new', key));
  assert.deepEqual(api.calls.map(call => call.method), ['track_new', 'successful_save']);
});

test('Save As overwrite fails closed without a captured destination preimage', async () => {
  const api = new FakeIntegration(); const sink = new Sink(); const key = {}; const c = new ProtectionController(api, local, sink);
  c.willSave({ scheme: 'untitled', path: '', key });
  await c.saved(file('/tmp/existing', key));
  assert.equal(api.calls.length, 0); assert.equal(sink.states.at(-1)?.[0], 'unsupported'); assert.equal(sink.failures.length, 1);
});

test('rename, delete, and close are bookkeeping only', async () => {
  const api = new FakeIntegration(); const c = new ProtectionController(api, local, new Sink());
  await c.opened(file('/tmp/a')); await c.renamed('/tmp/a', '/tmp/b'); await c.deleted('/tmp/b');
  await c.opened(file('/tmp/c')); await c.closed(file('/tmp/c'));
  assert.deepEqual(api.calls.map(call => call.method), ['track_existing', 'rename', 'forget', 'track_existing', 'forget']);
});

test('non-file, untrusted, remote, web, and unavailable states fail closed', async () => {
  for (const host of [{ trusted: false, remote: false, web: false }, { trusted: true, remote: true, web: false }, { trusted: true, remote: false, web: true }]) {
    const api = new FakeIntegration(); const sink = new Sink(); const c = new ProtectionController(api, host, sink);
    await c.opened(file('/tmp/a')); assert.equal(api.calls.length, 0); assert.equal(sink.states[0][0], 'unsupported');
  }
  const api = new FakeIntegration(); const sink = new Sink(); const c = new ProtectionController(api, local, sink);
  await c.opened({ scheme: 'git', path: '/tmp/a', key: {} }); assert.equal(api.calls.length, 0); assert.equal(sink.states.at(-1)?.[0], 'unsupported');
  const unavailable = new Sink(); new ProtectionController(undefined, local, unavailable); assert.equal(unavailable.states[0][0], 'unavailable');
});

test('process failure degrades protection and restart clears session tracking', async () => {
  const api = new FakeIntegration(); const sink = new Sink(); const c = new ProtectionController(api, local, sink);
  await c.opened(file('/tmp/a')); api.fail = true; await c.saved(file('/tmp/a'));
  assert.equal(sink.states.at(-1)?.[0], 'unavailable'); assert.equal(sink.failures.length, 1);
  const restarted = new FakeIntegration(); c.replaceIntegration(restarted); await c.opened(file('/tmp/a'));
  assert.deepEqual(restarted.calls.map(call => call.method), ['track_existing']);
});

test('failed or cancelled save has no publication boundary', async () => {
  const api = new FakeIntegration(); const c = new ProtectionController(api, local, new Sink()); const target = file('/tmp/a');
  await c.opened(target); c.changed(target); c.willSave(target);
  assert.deepEqual(api.calls.map(call => call.method), ['track_existing']);
});

test('production extension never writes the Bedit repository directly', async () => {
  const fs = await import('node:fs'); const path = await import('node:path');
  const production = ['controller.ts', 'extension.ts', 'protocol.ts'].map(name => fs.readFileSync(path.resolve(__dirname, '../../../src', name), 'utf8')).join('\n');
  assert.doesNotMatch(production, /BEDIT_HOME|\/access|\/backups|\/edits|writeFileSync|createWriteStream/);
});
