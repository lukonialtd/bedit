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
class Deferred<T> {
  readonly promise: Promise<T>;
  private complete!: (value: T) => void;
  constructor() { this.promise = new Promise(resolve => { this.complete = resolve; }); }
  resolve(value: T): void { this.complete(value); }
}
class ControlledIntegration extends FakeIntegration {
  gates: Array<{ method: string; path: unknown; deferred: Deferred<ProtocolResult> }> = [];
  block(method: string, path: string): Deferred<ProtocolResult> {
    const deferred = new Deferred<ProtocolResult>(); this.gates.push({ method, path, deferred }); return deferred;
  }
  override request(method: string, params: ProtocolResult = {}): Promise<ProtocolResult> {
    this.calls.push({ method, params });
    const index = this.gates.findIndex(gate => gate.method === method && gate.path === params.path);
    if (index >= 0) return this.gates.splice(index, 1)[0].deferred.promise;
    return Promise.resolve(method === 'successful_save' ? { created: true, revision: this.calls.length } : {});
  }
}
class Sink {
  states: Array<[ProtectionState, string]> = [];
  failures: string[] = [];
  status(state: ProtectionState, detail: string): void { this.states.push([state, detail]); }
  failure(message: string): void { this.failures.push(message); }
}
const file = (path: string, key: object = {}) => ({ scheme: 'file', path, key });
const local = { trusted: true, remote: false, web: false };
const waitForCalls = async (api: FakeIntegration, count: number): Promise<void> => {
  while (api.calls.length < count) await new Promise<void>(resolve => setImmediate(resolve));
};

test('open and dirty do not save; changed, repeated, no-op and autosave share one boundary', async () => {
  const api = new FakeIntegration(); const sink = new Sink(); const c = new ProtectionController(api, local, sink);
  await c.opened(file('/tmp/a'), Buffer.from('baseline')); c.changed(file('/tmp/a'));
  assert.deepEqual(api.calls.map(call => call.method), ['track_existing']);
  for (const value of ['one', 'two', 'three']) { await c.willSave(file('/tmp/a'), Buffer.from(value === 'one' ? 'baseline' : value === 'two' ? 'one' : 'two')); await c.saved(file('/tmp/a'), Buffer.from(value)); }
  assert.deepEqual(api.calls.map(call => call.method), ['track_existing', 'prepare_save', 'successful_save', 'prepare_save', 'successful_save', 'prepare_save', 'successful_save']);
  assert.equal(new Set(api.calls.filter(call => call.method === 'successful_save').map(call => call.params.save_id)).size, 3);
});

test('Save All publishes independently for multiple tracked files', async () => {
  const api = new FakeIntegration(); const c = new ProtectionController(api, local, new Sink());
  await c.opened(file('/tmp/a'), Buffer.from('a0')); await c.opened(file('/tmp/b'), Buffer.from('b0'));
  await Promise.all([c.willSave(file('/tmp/a'), Buffer.from('a0')), c.willSave(file('/tmp/b'), Buffer.from('b0'))]);
  await Promise.all([c.saved(file('/tmp/a'), Buffer.from('a')), c.saved(file('/tmp/b'), Buffer.from('b'))]);
  assert.deepEqual(api.calls.filter(call => call.method === 'successful_save').map(call => call.params.path).sort(), ['/tmp/a', '/tmp/b']);
});

test('new first save requires pre-create empty-preimage registration', async () => {
  const api = new FakeIntegration(); const sink = new Sink(); const key = {}; const c = new ProtectionController(api, local, sink);
  await c.willCreate(['/tmp/new']);
  await c.willSave(file('/tmp/new', key), Buffer.alloc(0));
  await c.saved(file('/tmp/new', key), Buffer.from('new'));
  assert.deepEqual(api.calls.map(call => call.method), ['track_new', 'prepare_save', 'successful_save']);
});

test('Save As overwrite binds the destination preimage captured at open', async () => {
  const api = new FakeIntegration(); const c = new ProtectionController(api, local, new Sink());
  await c.opened(file('/tmp/existing'), Buffer.from('destination preimage'));
  await c.willSave(file('/tmp/existing'), Buffer.from('destination preimage'));
  await c.saved(file('/tmp/existing'), Buffer.from('overwrite'));
  assert.equal(Buffer.from(((api.calls[0].params.content as ProtocolResult).data) as string, 'base64').toString(), 'destination preimage');
  assert.deepEqual(api.calls.map(call => call.method), ['track_existing', 'prepare_save', 'successful_save']);
});

test('destination change after preparation fails closed', async () => {
  const api = new FakeIntegration(); const sink = new Sink(); const c = new ProtectionController(api, local, sink);
  await c.opened(file('/tmp/existing'), Buffer.from('old'));
  await c.willSave(file('/tmp/existing'), Buffer.from('immediate'));
  c.cancelPrepared('/tmp/existing');
  await c.saved(file('/tmp/existing'), Buffer.from('overwrite'));
  assert.deepEqual(api.calls.map(call => call.method), ['track_existing', 'prepare_save']);
  assert.equal(sink.states.at(-1)?.[0], 'unsupported');
});

test('rename, delete, and close are bookkeeping only', async () => {
  const api = new FakeIntegration(); const c = new ProtectionController(api, local, new Sink());
  await c.opened(file('/tmp/a'), Buffer.from('a')); await c.renamed('/tmp/a', '/tmp/b'); await c.deleted('/tmp/b');
  await c.opened(file('/tmp/c'), Buffer.from('c')); await c.closed(file('/tmp/c'));
  assert.deepEqual(api.calls.map(call => call.method), ['track_existing', 'rename', 'forget', 'track_existing', 'forget']);
});

test('non-file, untrusted, remote, web, and unavailable states fail closed', async () => {
  for (const host of [{ trusted: false, remote: false, web: false }, { trusted: true, remote: true, web: false }, { trusted: true, remote: false, web: true }, { trusted: true, remote: false, web: false, privileged: true }]) {
    const api = new FakeIntegration(); const sink = new Sink(); const c = new ProtectionController(api, host, sink);
    await c.opened(file('/tmp/a'), Buffer.from('a')); assert.equal(api.calls.length, 0); assert.equal(sink.states[0][0], 'unsupported');
  }
  const api = new FakeIntegration(); const sink = new Sink(); const c = new ProtectionController(api, local, sink);
  await c.opened({ scheme: 'git', path: '/tmp/a', key: {} }, new Uint8Array()); assert.equal(api.calls.length, 0); assert.equal(sink.states.at(-1)?.[0], 'unsupported');
  const unavailable = new Sink(); new ProtectionController(undefined, local, unavailable); assert.equal(unavailable.states[0][0], 'unavailable');
});

test('process failure degrades protection and restart clears session tracking', async () => {
  const api = new FakeIntegration(); const sink = new Sink(); const c = new ProtectionController(api, local, sink);
  await c.opened(file('/tmp/a'), Buffer.from('a')); await c.willSave(file('/tmp/a'), Buffer.from('a')); api.fail = true; await c.saved(file('/tmp/a'), Buffer.from('save'));
  assert.equal(sink.states.at(-1)?.[0], 'unavailable'); assert.equal(sink.failures.length, 1);
  const restarted = new FakeIntegration(); c.replaceIntegration(restarted); await c.opened(file('/tmp/a'), Buffer.from('a'));
  assert.deepEqual(restarted.calls.map(call => call.method), ['track_existing', 'prepare_save', 'successful_save']);
});

test('failed or cancelled save has no publication boundary', async () => {
  const api = new FakeIntegration(); const c = new ProtectionController(api, local, new Sink()); const target = file('/tmp/a');
  await c.opened(target, Buffer.from('a')); c.changed(target);
  assert.deepEqual(api.calls.map(call => call.method), ['track_existing']);
});

test('production extension never writes the Bedit repository directly', async () => {
  const fs = await import('node:fs'); const path = await import('node:path');
  const production = ['controller.ts', 'extension.ts', 'protocol.ts'].map(name => fs.readFileSync(path.resolve(__dirname, '../../../src', name), 'utf8')).join('\n');
  assert.doesNotMatch(production, /BEDIT_HOME|\/access|\/backups|\/edits|writeFileSync|createWriteStream/);
});

test('a save waits for delayed existing-file tracking', async () => {
  const api = new ControlledIntegration(); const c = new ProtectionController(api, local, new Sink());
  const tracking = api.block('track_existing', '/tmp/a');
  const opening = c.opened(file('/tmp/a'), Buffer.from('baseline'));
  const preparing = c.willSave(file('/tmp/a'), Buffer.from('baseline'));
  const saving = c.saved(file('/tmp/a'), Buffer.from('persisted'));
  await waitForCalls(api, 1);
  assert.deepEqual(api.calls.map(call => call.method), ['track_existing']);
  tracking.resolve({}); await Promise.all([opening, preparing, saving]);
  assert.deepEqual(api.calls.map(call => call.method), ['track_existing', 'prepare_save', 'successful_save']);
  assert.equal(api.calls[2].params.content && (api.calls[2].params.content as ProtocolResult).data, Buffer.from('persisted').toString('base64'));
});

test('two delayed and three rapid saves retain ordered immutable bytes', async () => {
  const api = new ControlledIntegration(); const c = new ProtectionController(api, local, new Sink()); await c.opened(file('/tmp/a'), Buffer.from('baseline'));
  const firstGate = api.block('successful_save', '/tmp/a');
  await c.willSave(file('/tmp/a'), Buffer.from('baseline'));
  const first = c.saved(file('/tmp/a'), Buffer.from('one'));
  const mutable = Buffer.from('two'); const secondPrepare = c.willSave(file('/tmp/a'), Buffer.from('one'));
  await waitForCalls(api, 3);
  assert.equal(api.calls.filter(call => call.method === 'successful_save').length, 1);
  firstGate.resolve({ created: true, revision: 1 }); await Promise.all([first, secondPrepare]);
  const second = c.saved(file('/tmp/a'), mutable); mutable.fill(0); await second;
  for (const [before, after] of [['two','three'], ['three','four'], ['four','five']]) { await c.willSave(file('/tmp/a'), Buffer.from(before)); await c.saved(file('/tmp/a'), Buffer.from(after)); }
  const payloads = api.calls.filter(call => call.method === 'successful_save').map(call => Buffer.from(((call.params.content as ProtocolResult).data) as string, 'base64').toString());
  assert.deepEqual(payloads, ['one', 'two', 'three', 'four', 'five']);
});

test('interleaved files proceed independently', async () => {
  const api = new ControlledIntegration(); const c = new ProtectionController(api, local, new Sink());
  await Promise.all([c.opened(file('/tmp/a'), Buffer.from('a0')), c.opened(file('/tmp/b'), Buffer.from('b0'))]);
  const blockedA = api.block('successful_save', '/tmp/a');
  await Promise.all([c.willSave(file('/tmp/a'), Buffer.from('a0')), c.willSave(file('/tmp/b'), Buffer.from('b0'))]);
  const a = c.saved(file('/tmp/a'), Buffer.from('a'));
  const b = c.saved(file('/tmp/b'), Buffer.from('b'));
  await b;
  assert.deepEqual(api.calls.filter(call => call.method === 'successful_save').map(call => call.params.path), ['/tmp/a', '/tmp/b']);
  blockedA.resolve({ created: true, revision: 1 }); await a;
});

test('restart detaches pending old-agent work before retracking', async () => {
  const oldApi = new ControlledIntegration(); const sink = new Sink(); const c = new ProtectionController(oldApi, local, sink);
  const oldTracking = oldApi.block('track_existing', '/tmp/a'); const stale = c.opened(file('/tmp/a'), Buffer.from('old'));
  const newApi = new FakeIntegration(); c.replaceIntegration(newApi);
  await c.opened(file('/tmp/a'), Buffer.from('new')); oldTracking.resolve({}); await stale;
  await c.willSave(file('/tmp/a'), Buffer.from('new'));
  await c.saved(file('/tmp/a'), Buffer.from('new session'));
  assert.deepEqual(newApi.calls.map(call => call.method), ['track_existing', 'prepare_save', 'successful_save']);
  assert.equal(sink.failures.length, 0);
});

test('restart retains a successful save queued behind pending publication', async () => {
  const oldApi = new ControlledIntegration(); const c = new ProtectionController(oldApi, local, new Sink()); const target = file('/tmp/a');
  await c.opened(target, Buffer.from('zero')); await c.willSave(target, Buffer.from('zero'));
  const blocked = oldApi.block('successful_save', '/tmp/a');
  const first = c.saved(target, Buffer.from('one'));
  await waitForCalls(oldApi, 3);
  const secondPrepare = c.willSave(target, Buffer.from('one'));
  const newApi = new FakeIntegration(); c.replaceIntegration(newApi);
  const reopened = c.opened(target, Buffer.from('two'));
  blocked.resolve({ created: true, revision: 1 });
  await Promise.all([first, secondPrepare, reopened]);
  await c.saved(target, Buffer.from('two')); await c.whenIdle();
  const replayed = newApi.calls.filter(call => call.method === 'successful_save');
  assert.deepEqual(replayed.map(call => Buffer.from(((call.params.content as ProtocolResult).data) as string, 'base64').toString()), ['one', 'two']);
});
