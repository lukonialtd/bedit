import * as vscode from 'vscode';
import { readFileSync } from 'node:fs';
import { ProtectionController, ProtectionState } from './controller';
import { StdioIntegration } from './protocol';
import { discoverExecutable } from './discovery';
import { HistoryItem, HistoryProvider } from './history';

let integration: StdioIntegration | undefined;
let controller: ProtectionController | undefined;
let status: vscode.StatusBarItem;
let detail = 'not started';
let executableDetail = 'not resolved';
let failureReported = false;
let history: HistoryProvider | undefined;

function ref(document: vscode.TextDocument) {
  return { scheme: document.uri.scheme, path: document.uri.fsPath, key: document };
}

function update(state: ProtectionState, nextDetail: string): void {
  detail = nextDetail;
  const labels: Record<ProtectionState, string> = {
    protected: '$(shield) Bedit: protected', pending: '$(sync~spin) Bedit: pending',
    unavailable: '$(warning) Bedit: unavailable', unsupported: '$(circle-slash) Bedit: unsupported'
  };
  status.text = labels[state];
  status.tooltip = nextDetail;
  status.show();
}

function saved(document: vscode.TextDocument): void {
  if (document.uri.scheme !== 'file') {
    void controller?.saved(ref(document), new Uint8Array()).then(() => history?.refresh());
    return;
  }
  try {
    // Capture synchronously at the event boundary. Awaiting workspace.fs or
    // rereading in the agent could observe a later successful save.
    const persistedBytes = readFileSync(document.uri.fsPath);
    void controller?.saved(ref(document), persistedBytes).then(() => history?.refresh());
  } catch (error) {
    const message = `Bedit could not capture saved bytes: ${error instanceof Error ? error.message : String(error)}`;
    update('unavailable', message);
    void vscode.window.showWarningMessage(message);
  }
}

function willSave(event: vscode.TextDocumentWillSaveEvent): void {
  const document = event.document;
  if (document.uri.scheme !== 'file') return;
  try {
    const preimage = readFileSync(document.uri.fsPath);
    event.waitUntil((async () => {
      await controller?.willSave(ref(document), preimage);
      const confirmed = readFileSync(document.uri.fsPath);
      if (!Buffer.from(confirmed).equals(Buffer.from(preimage))) {
        controller?.cancelPrepared(document.uri.fsPath);
        const message = 'Bedit Save As protection is unavailable because the destination changed after preimage capture.';
        update('unsupported', message);
        void vscode.window.showWarningMessage(message);
      }
      return [];
    })());
  } catch (error) {
    const message = `Bedit could not capture the immediate save preimage: ${error instanceof Error ? error.message : String(error)}`;
    update('unsupported', message);
    void vscode.window.showWarningMessage(message);
  }
}

function opened(document: vscode.TextDocument): void {
  if (document.uri.scheme !== 'file') {
    void controller?.opened(ref(document), new Uint8Array());
    return;
  }
  try {
    // Save As opens the proven destination URI before onWillSave. Capture the
    // destination bytes here so the integration process never races a reread.
    void controller?.opened(ref(document), readFileSync(document.uri.fsPath));
  } catch (error) {
    const message = `Bedit could not capture open baseline: ${error instanceof Error ? error.message : String(error)}`;
    update('unavailable', message);
    void vscode.window.showWarningMessage(message);
  }
}

async function start(): Promise<void> {
  integration?.dispose();
  integration = undefined;
  const host = {
    trusted: vscode.workspace.isTrusted,
    remote: !!vscode.env.remoteName,
    web: vscode.env.uiKind === vscode.UIKind.Web,
    privileged: typeof process.getuid === 'function' && process.getuid() === 0
  };
  if (host.trusted && !host.remote && !host.web && !host.privileged) {
    try {
      const inspected = vscode.workspace.getConfiguration('bedit').inspect<string>('integrationPath');
      const discovered = discoverExecutable({
        globalOverride: inspected?.globalValue,
        workspaceOverride: inspected?.workspaceValue,
        home: process.env.HOME,
        path: process.env.PATH
      });
      if (!discovered.path) throw new Error(discovered.error ?? 'Local bedit-ide executable was not found.');
      executableDetail = `${discovered.path} (${discovered.source})`;
      integration = await StdioIntegration.start(discovered.path);
      failureReported = false;
    } catch (error) {
      executableDetail = 'unavailable';
      update('unavailable', error instanceof Error ? error.message : String(error));
    }
  }
  if (controller) controller.replaceIntegration(integration, host);
  else controller = new ProtectionController(integration, host, {
      status: update,
      failure: message => {
        if (!failureReported) { failureReported = true; void vscode.window.showWarningMessage(message); }
      }
    });
  for (const document of vscode.workspace.textDocuments) opened(document);
  await controller.whenIdle();
}

export async function activate(context: vscode.ExtensionContext): Promise<{ whenIdle(): Promise<void>; statusDetail(): string; diagnostics(): object; historyRecords(): Promise<object[]>; openRevision(revision: number): Promise<void>; showDiff(revision: number): Promise<void>; restoreRevision(revision: number): Promise<void> }> {
  status = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 20);
  status.command = 'bedit.showStatus';
  context.subscriptions.push(status);
  context.subscriptions.push(vscode.commands.registerCommand('bedit.showStatus', () => vscode.window.showInformationMessage(
    `Bedit: ${detail}\nExecutable: ${executableDetail}\nProtocol: ${integration?.protocolVersion ?? 'unavailable'}\nBedit version: ${integration?.beditVersion ?? 'unavailable'}`
  )));
  context.subscriptions.push(vscode.commands.registerCommand('bedit.restartIntegration', start));
  history = new HistoryProvider(() => integration, start, message => { update('unavailable', message); void vscode.window.showWarningMessage(message); });
  context.subscriptions.push(vscode.window.registerTreeDataProvider('bedit.history', history));
  context.subscriptions.push(vscode.workspace.registerTextDocumentContentProvider('bedit-history', history));
  context.subscriptions.push(vscode.commands.registerCommand('bedit.showHistory', async () => { await history?.refresh(); await vscode.commands.executeCommand('bedit.history.focus'); }));
  context.subscriptions.push(vscode.commands.registerCommand('bedit.openTimeline', async () => { await history?.refresh(); await vscode.commands.executeCommand('bedit.history.focus'); }));
  context.subscriptions.push(vscode.commands.registerCommand('bedit.openRevision', (item?: HistoryItem) => history?.open(item)));
  context.subscriptions.push(vscode.commands.registerCommand('bedit.showDiff', (item?: HistoryItem) => history?.diff(item)));
  context.subscriptions.push(vscode.commands.registerCommand('bedit.restoreRevision', (item?: HistoryItem) => history?.restore(item)));
  context.subscriptions.push(vscode.commands.registerCommand('bedit.refreshHistory', () => history?.refresh()));
  context.subscriptions.push(vscode.commands.registerCommand('bedit.loadMoreHistory', () => history?.loadMore()));
  context.subscriptions.push(vscode.window.onDidChangeActiveTextEditor(() => { void history?.refresh(); }));
  context.subscriptions.push(vscode.workspace.onDidGrantWorkspaceTrust(start));
  context.subscriptions.push(vscode.workspace.onDidOpenTextDocument(opened));
  context.subscriptions.push(vscode.workspace.onDidChangeTextDocument(event => controller?.changed(ref(event.document))));
  context.subscriptions.push(vscode.workspace.onWillSaveTextDocument(willSave));
  context.subscriptions.push(vscode.workspace.onDidSaveTextDocument(saved));
  context.subscriptions.push(vscode.workspace.onWillCreateFiles(event => event.waitUntil(controller?.willCreate(event.files.filter(uri => uri.scheme === 'file').map(uri => uri.fsPath)) ?? Promise.resolve())));
  context.subscriptions.push(vscode.workspace.onDidCreateFiles(event => controller?.didCreate(event.files.map(uri => uri.fsPath))));
  context.subscriptions.push(vscode.workspace.onDidRenameFiles(event => Promise.all(event.files.map(pair => pair.oldUri.scheme === 'file' && pair.newUri.scheme === 'file' ? controller?.renamed(pair.oldUri.fsPath, pair.newUri.fsPath) : undefined))));
  context.subscriptions.push(vscode.workspace.onDidDeleteFiles(event => Promise.all(event.files.filter(uri => uri.scheme === 'file').map(uri => controller?.deleted(uri.fsPath)))));
  context.subscriptions.push(vscode.workspace.onDidCloseTextDocument(document => controller?.closed(ref(document))));
  await start();
  return {
    whenIdle: () => controller?.whenIdle() ?? Promise.resolve(),
    statusDetail: () => detail,
    historyRecords: async () => { await history?.refresh(); return history?.snapshot() ?? []; },
    openRevision: async revision => { const item = history?.item(revision); if (!item) throw new Error('revision unavailable'); await history?.open(item); },
    showDiff: async revision => { const item = history?.item(revision); if (!item) throw new Error('revision unavailable'); await history?.diff(item); },
    restoreRevision: async revision => { const item = history?.item(revision); if (!item) throw new Error('revision unavailable'); const document = vscode.workspace.textDocuments.find(doc => doc.uri.scheme === 'file' && doc.uri.fsPath === item.path); await history?.restoreConfirmed(item, document); },
    diagnostics: () => ({
      executable: integration?.executablePath ?? executableDetail,
      protocol: integration?.protocolVersion,
      beditVersion: integration?.beditVersion,
      capabilities: integration?.capabilityState,
      protection: detail
    })
  };
}

export function deactivate(): void { integration?.dispose(); }
