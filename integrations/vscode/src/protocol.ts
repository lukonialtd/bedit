import { ChildProcessWithoutNullStreams, spawn } from 'node:child_process';
import { createInterface, Interface } from 'node:readline';

export interface ProtocolResult { [key: string]: unknown }
interface WireResponse {
  v: number;
  id: string;
  ok: boolean;
  result?: ProtocolResult;
  error?: { code: string; message: string; retryable: boolean };
}

export class ProtocolFailure extends Error {
  constructor(public readonly code: string, message: string, public readonly retryable: boolean) {
    super(message);
  }
}

export interface Integration {
  request(method: string, params?: ProtocolResult, stableId?: string): Promise<ProtocolResult>;
  dispose(): void;
}

export class StdioIntegration implements Integration {
  private child: ChildProcessWithoutNullStreams;
  private lines: Interface;
  private nextId = 0;
  private pending = new Map<string, { resolve: (value: ProtocolResult) => void; reject: (error: Error) => void }>();
  private dead: Error | undefined;

  private constructor(public readonly executablePath: string) {
    this.child = spawn(executablePath, [], { stdio: ['pipe', 'pipe', 'pipe'], shell: false });
    this.lines = createInterface({ input: this.child.stdout });
    this.lines.on('line', line => this.receive(line));
    this.child.stderr.resume();
    this.child.once('error', error => this.failAll(error));
    this.child.once('exit', (code, signal) => this.failAll(new Error(`Bedit integration exited (${signal ?? code ?? 'unknown'})`)));
  }

  static async start(command: string): Promise<StdioIntegration> {
    const integration = new StdioIntegration(command);
    const hello = await integration.request('hello', { versions: [1], client: 'vscode' });
    const capabilities = await integration.request('capabilities');
    if (capabilities.remote_files !== false || capabilities.save_as_overwrite !== true || capabilities.prepare_save !== true) {
      integration.dispose();
      throw new Error('Bedit integration returned unsafe IDE-1 capabilities');
    }
    integration.protocolVersion = Number(hello.version);
    integration.beditVersion = String(hello.bedit_version ?? 'unknown');
    integration.capabilityState = capabilities;
    return integration;
  }

  protocolVersion = 0;
  beditVersion = 'unknown';
  capabilityState: ProtocolResult = {};

  request(method: string, params: ProtocolResult = {}, stableId?: string): Promise<ProtocolResult> {
    if (this.dead) return Promise.reject(this.dead);
    const id = stableId ?? `vscode-${process.pid}-${++this.nextId}`;
    if (this.pending.has(id)) return Promise.reject(new Error(`duplicate in-flight request id: ${id}`));
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject });
      this.child.stdin.write(`${JSON.stringify({ v: 1, id, method, params })}\n`, error => {
        if (error) {
          this.pending.delete(id);
          reject(error);
        }
      });
    });
  }

  dispose(): void {
    this.lines.close();
    this.child.kill();
    this.failAll(new Error('Bedit integration stopped'));
  }

  private receive(line: string): void {
    let response: WireResponse;
    try { response = JSON.parse(line) as WireResponse; }
    catch { this.failAll(new Error('Bedit integration emitted invalid JSON')); return; }
    const pending = this.pending.get(response.id);
    if (!pending) return;
    this.pending.delete(response.id);
    if (response.v !== 1) pending.reject(new Error('Bedit integration response version mismatch'));
    else if (response.ok && response.result) pending.resolve(response.result);
    else pending.reject(new ProtocolFailure(response.error?.code ?? 'invalid_response', response.error?.message ?? 'Invalid integration response', response.error?.retryable ?? false));
  }

  private failAll(error: Error): void {
    if (this.dead) return;
    this.dead = error;
    for (const pending of this.pending.values()) pending.reject(error);
    this.pending.clear();
  }
}
