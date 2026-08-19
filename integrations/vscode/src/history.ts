import { randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';
import * as vscode from 'vscode';
import { Integration, ProtocolResult } from './protocol';
import { eligibleHistoryPath, previousRevision } from './historyModel';

export interface HistoryRecord {
  revision: number; epoch: number; editor: string; actor: string; tag?: string; kind: 'edit' | 'access';
}

export class HistoryItem extends vscode.TreeItem {
  constructor(public readonly path: string, public readonly record: HistoryRecord) {
    super(`Revision ${record.revision}`, vscode.TreeItemCollapsibleState.None);
    this.description = `${new Date(record.epoch * 1000).toLocaleString()} · ${record.editor} · ${record.actor}`;
    this.tooltip = `${path}\nRevision ${record.revision}\n${this.description}`;
    this.contextValue = 'beditHistoryRevision';
    this.command = { command: 'bedit.openRevision', title: 'Open Revision', arguments: [this] };
    this.iconPath = new vscode.ThemeIcon(record.kind === 'access' ? 'eye' : 'history');
  }
}

interface HistoricalIdentity { path: string; revision: number }

export class HistoryProvider implements vscode.TreeDataProvider<HistoryItem>, vscode.TextDocumentContentProvider {
  private readonly changed = new vscode.EventEmitter<HistoryItem | undefined>();
  readonly onDidChangeTreeData = this.changed.event;
  private readonly documents = new Map<string, HistoricalIdentity>();
  private path: string | undefined;
  private records: HistoryRecord[] = [];
  private nextOffset: number | undefined;

  constructor(
    private readonly integration: () => Integration | undefined,
    private readonly restart: () => Promise<void>,
    private readonly report: (message: string) => void,
  ) {}

  getTreeItem(item: HistoryItem): vscode.TreeItem { return item; }
  getChildren(): HistoryItem[] { return this.path ? this.records.map(row => new HistoryItem(this.path!, row)) : []; }

  activePath(): string | undefined {
    const editor = vscode.window.activeTextEditor;
    const activeTab = vscode.window.tabGroups.activeTabGroup.activeTab;
    this.path = eligibleHistoryPath({
      scheme: editor?.document.uri.scheme,
      fsPath: editor?.document.uri.fsPath,
      isDiff: activeTab?.input instanceof vscode.TabInputTextDiff,
    });
    return this.path;
  }

  async refresh(reset = true): Promise<void> {
    const path = this.activePath();
    if (!path) { this.records = []; this.nextOffset = undefined; this.changed.fire(undefined); return; }
    const api = this.integration();
    if (!api) { this.report('Bedit history is unavailable. Restart the integration and try again.'); return; }
    try {
      const offset = reset ? 0 : (this.nextOffset ?? 0);
      const result = await api.request('list_history', { path, limit: 50, offset });
      const rows = (result.records as HistoryRecord[] | undefined) ?? [];
      if (this.activePath() !== path) return;
      this.records = reset ? rows : [...this.records, ...rows];
      this.nextOffset = typeof result.next_offset === 'number' ? result.next_offset : undefined;
      this.changed.fire(undefined);
    } catch (error) { this.report(`Bedit history failed: ${message(error)}`); }
  }

  async loadMore(): Promise<void> { if (this.nextOffset !== undefined) await this.refresh(false); }
  snapshot(): HistoryRecord[] { return [...this.records]; }
  item(revision: number): HistoryItem | undefined {
    return this.path ? this.records.filter(row => row.revision === revision).map(row => new HistoryItem(this.path!, row))[0] : undefined;
  }

  historicalUri(path: string, revision: number): vscode.Uri {
    const token = randomUUID(); this.documents.set(token, { path, revision });
    return vscode.Uri.parse(`bedit-history:/revision/${token}`);
  }

  async provideTextDocumentContent(uri: vscode.Uri): Promise<string> {
    if (uri.scheme !== 'bedit-history') throw new Error('Unsupported Bedit historical URI');
    const token = uri.path.match(/^\/revision\/([0-9a-f-]{36})$/)?.[1];
    const identity = token ? this.documents.get(token) : undefined;
    if (!identity) throw new Error('Unknown or malformed Bedit historical revision identity');
    const api = this.integration(); if (!api) throw new Error('Bedit integration is unavailable');
    const result = await api.request('revision_read', { path: identity.path, revision: identity.revision });
    if (result.encoding !== 'base64' || typeof result.content !== 'string') throw new Error('Invalid revision response');
    return Buffer.from(result.content, 'base64').toString('utf8');
  }

  async open(item?: HistoryItem): Promise<void> {
    const selected = item ?? await this.pick(); if (!selected) return;
    const document = await vscode.workspace.openTextDocument(this.historicalUri(selected.path, selected.record.revision));
    await vscode.window.showTextDocument(document, { preview: true });
  }

  async diff(item?: HistoryItem): Promise<void> {
    const selected = item ?? await this.pick(); if (!selected) return;
    const previous = previousRevision(selected.record.revision);
    if (previous === undefined) {
      void vscode.window.showInformationMessage('The first Bedit revision has no previous revision.');
      return;
    }
    const left = this.historicalUri(selected.path, previous);
    const right = this.historicalUri(selected.path, selected.record.revision);
    await vscode.commands.executeCommand('vscode.diff', left, right, `Bedit: revision ${previous} ↔ ${selected.record.revision}`);
  }

  async restore(item?: HistoryItem): Promise<void> {
    const selected = item ?? await this.pick(); if (!selected) return;
    const document = vscode.workspace.textDocuments.find(doc => doc.uri.scheme === 'file' && doc.uri.fsPath === selected.path);
    if (document?.isDirty) {
      const choice = await vscode.window.showWarningMessage('Save or explicitly discard unsaved changes before restoring Bedit history.', 'Save', 'Discard', 'Cancel');
      if (choice === 'Save') { if (!await document.save()) return; }
      else if (choice === 'Discard') {
        await vscode.window.showTextDocument(document); await vscode.commands.executeCommand('workbench.action.files.revert');
        if (document.isDirty) return;
      } else return;
    }
    const confirmation = await vscode.window.showWarningMessage(`Restore ${selected.path} to revision ${selected.record.revision}?`, { modal: true }, 'Restore');
    if (confirmation !== 'Restore') return;
    await this.restoreConfirmed(selected, document);
  }

  async restoreConfirmed(selected: HistoryItem, document?: vscode.TextDocument): Promise<void> {
    if (document?.isDirty) throw new Error('Dirty documents cannot be restored');
    const expected = readFileSync(selected.path);
    const restoreId = randomUUID();
    const params: ProtocolResult = { path: selected.path, revision: selected.record.revision, restore_id: restoreId,
      content: { encoding: 'base64', data: expected.toString('base64') } };
    try {
      let api = this.integration(); if (!api) throw new Error('Bedit integration is unavailable');
      let result: ProtocolResult;
      try { result = await api.request('restore', params, `restore-${restoreId}`); }
      catch { await this.restart(); api = this.integration(); if (!api) throw new Error('Bedit integration restart failed'); result = await api.request('restore', params, `restore-retry-${restoreId}`); }
      if (result.state !== 'completed' && result.state !== 'recovered') throw new Error('Bedit did not confirm restore completion');
      if (document) { await vscode.window.showTextDocument(document); await vscode.commands.executeCommand('workbench.action.files.revert'); }
      await this.refresh();
      void vscode.window.showInformationMessage(`Bedit restored revision ${selected.record.revision}.`);
    } catch (error) { this.report(`Bedit restore failed: ${message(error)}`); }
  }

  private async pick(): Promise<HistoryItem | undefined> {
    await this.refresh();
    const picks = this.records.map(record => ({ label: `Revision ${record.revision}`, description: `${record.editor} · ${record.actor}`, item: new HistoryItem(this.path!, record) }));
    return (await vscode.window.showQuickPick(picks, { placeHolder: 'Select a Bedit revision' }))?.item;
  }
}

function message(error: unknown): string { return error instanceof Error ? error.message : String(error); }
