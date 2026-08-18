import { Integration, ProtocolResult } from './protocol';

export type ProtectionState = 'protected' | 'pending' | 'unavailable' | 'unsupported';
export interface FileRef { scheme: string; path: string; key: object }
export interface HostState { trusted: boolean; remote: boolean; web: boolean }
export interface NoticeSink { status(state: ProtectionState, detail: string): void; failure(message: string): void }

export class ProtectionController {
  private tracked = new Set<string>();
  private pendingNew = new Set<string>();
  private untitledWillSave = new WeakSet<object>();
  private saveSequence = 0;

  constructor(private integration: Integration | undefined, private readonly host: HostState, private readonly sink: NoticeSink) {
    this.publishHostState();
  }

  replaceIntegration(integration: Integration | undefined): void {
    this.integration = integration;
    this.tracked.clear();
    this.pendingNew.clear();
    this.publishHostState();
  }

  async opened(file: FileRef): Promise<void> {
    if (!this.supports(file) || this.tracked.has(file.path)) return;
    await this.call('track_existing', { path: file.path }, () => {
      this.tracked.add(file.path);
      this.sink.status('protected', file.path);
    });
  }

  changed(file: FileRef): void {
    if (this.supports(file) && this.tracked.has(file.path)) this.sink.status('pending', file.path);
  }

  willSave(file: FileRef): void {
    if (file.scheme === 'untitled') this.untitledWillSave.add(file.key);
  }

  async willCreate(paths: string[]): Promise<void> {
    for (const path of paths) {
      await this.call('track_new', { path }, () => {
        this.pendingNew.add(path);
        this.tracked.add(path);
        this.sink.status('pending', path);
      });
    }
  }

  didCreate(_paths: string[]): void {
    // onDidCreateFiles is observational only: after creation is too late to
    // establish an empty preimage. onWillCreateFiles owns that safety gate.
  }

  async saved(file: FileRef): Promise<void> {
    if (!this.supports(file)) return;
    const wasUntitled = this.untitledWillSave.has(file.key);
    this.untitledWillSave.delete(file.key);
    if (wasUntitled && !this.pendingNew.has(file.path)) {
      this.sink.status('unsupported', 'Save As destination preimage was not captured');
      this.sink.failure('Bedit could not protect this Save As because VS Code did not expose the destination before overwrite.');
      return;
    }
    if (!this.tracked.has(file.path)) {
      this.sink.status('unsupported', 'Untracked save destination');
      this.sink.failure('Bedit did not publish history for an untracked save destination.');
      return;
    }
    const saveId = `vscode-save-${process.pid}-${++this.saveSequence}`;
    await this.call('successful_save', { path: file.path, save_id: saveId }, result => {
      this.pendingNew.delete(file.path);
      this.sink.status('protected', result.created ? `revision ${String(result.revision)}` : 'no changes');
    });
  }

  async renamed(oldPath: string, newPath: string): Promise<void> {
    if (!this.active() || !this.tracked.has(oldPath)) return;
    await this.call('rename', { old_path: oldPath, new_path: newPath }, () => {
      this.tracked.delete(oldPath);
      this.pendingNew.delete(oldPath);
      this.tracked.add(newPath);
      this.sink.status('protected', newPath);
    });
  }

  async deleted(path: string): Promise<void> { await this.forget(path); }
  async closed(file: FileRef): Promise<void> { if (file.scheme === 'file') await this.forget(file.path); }

  private async forget(path: string): Promise<void> {
    if (!this.active() || !this.tracked.has(path)) return;
    await this.call('forget', { path }, () => {
      this.tracked.delete(path);
      this.pendingNew.delete(path);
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
    return this.host.trusted && !this.host.remote && !this.host.web && !!this.integration;
  }

  private publishHostState(): void {
    if (!this.host.trusted) this.sink.status('unsupported', 'workspace is not trusted');
    else if (this.host.remote) this.sink.status('unsupported', 'remote workspace files require a future local/remote bridge');
    else if (this.host.web) this.sink.status('unsupported', 'VS Code Web is unsupported');
    else if (!this.integration) this.sink.status('unavailable', 'integration process is unavailable');
    else this.sink.status('protected', 'integration ready');
  }

  private async call(method: string, params: ProtocolResult, success: (result: ProtocolResult) => void): Promise<void> {
    if (!this.integration) return;
    try { success(await this.integration.request(method, params)); }
    catch (error) {
      this.sink.status('unavailable', error instanceof Error ? error.message : String(error));
      this.sink.failure(`Bedit protection failed: ${error instanceof Error ? error.message : String(error)}`);
    }
  }
}
