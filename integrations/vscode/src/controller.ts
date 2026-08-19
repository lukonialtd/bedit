import { Integration, ProtocolResult } from './protocol';

export type ProtectionState = 'protected' | 'pending' | 'unavailable' | 'unsupported';
export interface FileRef { scheme: string; path: string; key: object }
export interface HostState { trusted: boolean; remote: boolean; web: boolean; privileged?: boolean }
export interface NoticeSink { status(state: ProtectionState, detail: string): void; failure(message: string): void }
interface PendingSave { saveId: string; content: Buffer; preimage: Buffer; generation: number }

export class ProtectionController {
  private tracked = new Set<string>();
  private pendingNew = new Set<string>();
  private prepared = new Map<string, Buffer[]>();
  private pendingSaves = new Map<string, PendingSave[]>();
  private saveSequence = 0;
  private generation = 0;
  private queues = new Map<string, Promise<void>>();

  constructor(private integration: Integration | undefined, private host: HostState, private readonly sink: NoticeSink) {
    this.publishHostState();
  }

  replaceIntegration(integration: Integration | undefined, host: HostState = this.host): void {
    this.generation += 1;
    this.integration = integration;
    this.host = host;
    this.tracked.clear();
    this.pendingNew.clear();
    this.queues.clear();
    this.publishHostState();
  }

  async whenIdle(): Promise<void> {
    while (this.queues.size > 0) {
      await Promise.all([...new Set(this.queues.values())]);
    }
  }

  async opened(file: FileRef, persistedBytes: Uint8Array): Promise<void> {
    if (!this.supports(file)) return;
    const immutableBytes = Buffer.from(persistedBytes);
    await this.enqueue(file.path, async (generation, integration) => {
      if (this.tracked.has(file.path)) return;
      await this.call(generation, integration, 'track_existing', {
        path: file.path,
        content: { encoding: 'base64', data: immutableBytes.toString('base64') }
      }, () => {
        this.tracked.add(file.path);
        this.sink.status('protected', file.path);
      });
      if (this.tracked.has(file.path)) await this.replayPending(file.path, generation, integration);
    });
  }

  changed(file: FileRef): void {
    if (this.supports(file) && this.tracked.has(file.path)) this.sink.status('pending', file.path);
  }

  async willCreate(paths: string[]): Promise<void> {
    await Promise.all(paths.map(path => this.enqueue(path, async (generation, integration) => {
      await this.call(generation, integration, 'track_new', { path }, () => {
          this.pendingNew.add(path);
          this.tracked.add(path);
          this.sink.status('pending', path);
        });
    })));
  }

  didCreate(_paths: string[]): void {
    // onDidCreateFiles is observational only: after creation is too late to
    // establish an empty preimage. onWillCreateFiles owns that safety gate.
  }

  async willSave(file: FileRef, persistedBytes: Uint8Array): Promise<void> {
    if (!this.supports(file)) return;
    const immutableBytes = Buffer.from(persistedBytes);
    const prepared = this.prepared.get(file.path) ?? [];
    prepared.push(immutableBytes);
    this.prepared.set(file.path, prepared);
    await this.enqueue(file.path, async (generation, integration) => {
      if (!this.tracked.has(file.path)) {
        this.sink.status('unsupported', 'Untracked save destination');
        return;
      }
      await this.call(generation, integration, 'prepare_save', {
        path: file.path,
        content: { encoding: 'base64', data: immutableBytes.toString('base64') }
      }, () => undefined);
    });
  }

  cancelPrepared(path: string): void {
    const prepared = this.prepared.get(path) ?? [];
    prepared.pop();
    if (prepared.length === 0) this.prepared.delete(path);
    this.sink.status('unsupported', 'Save destination changed after preimage capture');
  }

  async saved(file: FileRef, persistedBytes: Uint8Array): Promise<void> {
    if (!this.supports(file)) return;
    const immutableBytes = Buffer.from(persistedBytes);
    const saveId = `vscode-save-${process.pid}-${++this.saveSequence}`;
    const prepared = this.prepared.get(file.path) ?? [];
    const preimage = prepared.shift();
    if (prepared.length === 0) this.prepared.delete(file.path);
    if (!preimage) {
      this.sink.status('unsupported', 'Save preimage was not proven');
      this.sink.failure('Bedit did not publish history because the immediate save preimage was unavailable.');
      return;
    }
    const pending = this.pendingSaves.get(file.path) ?? [];
    pending.push({ saveId, content: immutableBytes, preimage, generation: this.generation });
    this.pendingSaves.set(file.path, pending);
    await this.enqueue(file.path, async (generation, integration) => {
      if (!this.tracked.has(file.path)) {
        this.sink.status('unsupported', 'Untracked save destination');
        this.sink.failure('Bedit did not publish history for an untracked save destination.');
        return;
      }
      await this.call(generation, integration, 'successful_save', {
        path: file.path,
        save_id: saveId,
        content: { encoding: 'base64', data: immutableBytes.toString('base64') }
      }, result => {
        this.removePending(file.path, saveId);
        this.pendingNew.delete(file.path);
        this.sink.status('protected', result.created ? `revision ${String(result.revision)}` : 'no changes');
      });
    });
  }

  private async replayPending(path: string, generation: number, integration: Integration): Promise<void> {
    for (const pending of [...(this.pendingSaves.get(path) ?? [])].filter(save => save.generation < generation)) {
      await this.call(generation, integration, 'prepare_save', {
        path,
        content: { encoding: 'base64', data: pending.preimage.toString('base64') }
      }, () => undefined);
      await this.call(generation, integration, 'successful_save', {
        path,
        save_id: pending.saveId,
        content: { encoding: 'base64', data: pending.content.toString('base64') }
      }, result => {
        this.removePending(path, pending.saveId);
        this.sink.status('protected', result.created ? `revision ${String(result.revision)}` : 'no changes');
      });
    }
  }

  private removePending(path: string, saveId: string): void {
    const remaining = (this.pendingSaves.get(path) ?? []).filter(save => save.saveId !== saveId);
    if (remaining.length === 0) this.pendingSaves.delete(path); else this.pendingSaves.set(path, remaining);
  }

  async renamed(oldPath: string, newPath: string): Promise<void> {
    if (!this.active()) return;
    await this.enqueuePair(oldPath, newPath, async (generation, integration) => {
      if (!this.tracked.has(oldPath)) return;
      await this.call(generation, integration, 'rename', { old_path: oldPath, new_path: newPath }, () => {
        this.tracked.delete(oldPath);
        this.pendingNew.delete(oldPath);
        this.prepared.delete(oldPath);
        this.tracked.add(newPath);
        this.sink.status('protected', newPath);
      });
    });
  }

  async deleted(path: string): Promise<void> { await this.forget(path); }
  async closed(file: FileRef): Promise<void> { if (file.scheme === 'file') await this.forget(file.path); }

  private async forget(path: string): Promise<void> {
    if (!this.active()) return;
    await this.enqueue(path, async (generation, integration) => {
      if (!this.tracked.has(path)) return;
      await this.call(generation, integration, 'forget', { path }, () => {
        this.tracked.delete(path);
        this.pendingNew.delete(path);
        this.prepared.delete(path);
      });
    });
  }

  private supports(file: FileRef): boolean {
    if (!this.active()) return false;
    if (file.scheme !== 'file') {
      this.sink.status('unsupported', `URI scheme ${file.scheme}`);
      return false;
    }
    return true;
  }

  private active(): boolean {
    return this.host.trusted && !this.host.remote && !this.host.web && !this.host.privileged && !!this.integration;
  }

  private publishHostState(): void {
    if (!this.host.trusted) this.sink.status('unsupported', 'workspace is not trusted');
    else if (this.host.remote) this.sink.status('unsupported', 'remote workspace files require a future local/remote bridge');
    else if (this.host.web) this.sink.status('unsupported', 'VS Code Web is unsupported');
    else if (this.host.privileged) this.sink.status('unsupported', 'privileged/root IDE editing is unsupported');
    else if (!this.integration) this.sink.status('unavailable', 'integration process is unavailable');
    else this.sink.status('protected', 'integration ready');
  }

  private enqueue(path: string, operation: (generation: number, integration: Integration) => Promise<void>): Promise<void> {
    const generation = this.generation;
    const prior = this.queues.get(path) ?? Promise.resolve();
    const current = prior.catch(() => undefined).then(async () => {
      if (generation !== this.generation || !this.integration) return;
      await operation(generation, this.integration);
    });
    this.queues.set(path, current);
    void current.finally(() => { if (this.queues.get(path) === current) this.queues.delete(path); });
    return current;
  }

  private enqueuePair(first: string, second: string, operation: (generation: number, integration: Integration) => Promise<void>): Promise<void> {
    const generation = this.generation;
    const priors = [...new Set([this.queues.get(first), this.queues.get(second)].filter((value): value is Promise<void> => !!value))];
    const current = Promise.all(priors.map(prior => prior.catch(() => undefined))).then(async () => {
      if (generation !== this.generation || !this.integration) return;
      await operation(generation, this.integration);
    });
    this.queues.set(first, current); this.queues.set(second, current);
    void current.finally(() => {
      if (this.queues.get(first) === current) this.queues.delete(first);
      if (this.queues.get(second) === current) this.queues.delete(second);
    });
    return current;
  }

  private async call(generation: number, integration: Integration, method: string, params: ProtocolResult, success: (result: ProtocolResult) => void): Promise<void> {
    try {
      const result = await integration.request(method, params);
      if (generation === this.generation && integration === this.integration) success(result);
    }
    catch (error) {
      if (generation !== this.generation || integration !== this.integration) return;
      this.sink.status('unavailable', error instanceof Error ? error.message : String(error));
      this.sink.failure(`Bedit protection failed: ${error instanceof Error ? error.message : String(error)}`);
    }
  }
}
