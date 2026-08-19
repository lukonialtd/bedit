import assert from 'node:assert/strict';
import { existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import * as vscode from 'vscode';
import WebSocket from 'ws';

const root = process.env.BEDIT_EDH_ROOT!;
const workspace = join(root, 'workspace');
const access = join(process.env.BEDIT_HOME!, 'access');

function revisionCount(): number { return existsSync(access) ? readdirSync(access).filter(name => name.endsWith('::_::a')).length : 0; }
function backupContents(): string[] {
  const backups = join(process.env.BEDIT_HOME!, 'backups');
  return existsSync(backups) ? readdirSync(backups).map(name => readFileSync(join(backups, name), 'utf8')) : [];
}
interface BeditTestApi {
  whenIdle(): Promise<void>;
  statusDetail(): string;
  historyRecords(): Promise<Array<{ revision: number; editor: string }>>;
  openRevision(revision: number): Promise<void>;
  showDiff(revision: number): Promise<void>;
}
let bedit: BeditTestApi;
let cdp: Cdp;
async function settle(): Promise<void> { await bedit.whenIdle(); }
async function waitFor(condition: () => boolean | Promise<boolean>, message: string): Promise<void> {
  for (let attempt = 0; attempt < 500; attempt += 1) {
    if (await condition()) return;
    await new Promise<void>(resolve => setTimeout(resolve, 10));
  }
  throw new Error(message);
}
class Cdp {
  private nextId = 0;
  private pending = new Map<number, (value: unknown) => void>();
  private constructor(private readonly socket: WebSocket) {
    socket.on('message', data => {
      const message = JSON.parse(data.toString()) as { id?: number; result?: unknown; error?: unknown };
      if (message.id !== undefined) { this.pending.get(message.id)?.(message.error ?? message.result); this.pending.delete(message.id); }
    });
  }
  static async connect(): Promise<Cdp> {
    let endpoint = '';
    await waitFor(async () => {
      try {
        const pages = await (await fetch(`http://127.0.0.1:${process.env.BEDIT_CDP_PORT}/json/list`)).json() as Array<{ type: string; url: string; title: string; webSocketDebuggerUrl: string }>;
        endpoint = pages.find(page => page.type === 'page' && page.url.includes('workbench'))?.webSocketDebuggerUrl ?? '';
        return !!endpoint;
      } catch { return false; }
    }, 'VS Code DevTools endpoint was unavailable');
    const socket = new WebSocket(endpoint);
    await new Promise<void>((resolve, reject) => { socket.once('open', resolve); socket.once('error', reject); });
    return new Cdp(socket);
  }
  command(method: string, params: object = {}): Promise<unknown> {
    const id = ++this.nextId;
    return new Promise(resolve => { this.pending.set(id, resolve); this.socket.send(JSON.stringify({ id, method, params })); });
  }
  async evaluate(expression: string): Promise<unknown> {
    const response = await this.command('Runtime.evaluate', { expression, returnByValue: true }) as { result?: { value?: unknown } };
    return response.result?.value;
  }
  async waitFor(expression: string, message: string): Promise<void> {
    await waitFor(async () => Boolean(await this.evaluate(expression)), message);
  }
  async replaceText(value: string): Promise<void> {
    await this.evaluate(`document.activeElement.select()`);
    await this.command('Input.insertText', { text: value });
  }
  dispose(): void { this.socket.close(); }
}
async function open(name: string): Promise<vscode.TextDocument> {
  const document = await vscode.workspace.openTextDocument(vscode.Uri.file(join(workspace, name)));
  await vscode.window.showTextDocument(document);
  await settle();
  return document;
}

async function saveAs(target?: string, confirmOverwrite = false): Promise<string> {
  await cdp.waitFor(`!document.activeElement?.getAttribute('aria-label')?.startsWith('Folder path')`, 'previous Save As picker did not close');
  const operation = vscode.commands.executeCommand('workbench.action.files.saveAs');
  await cdp.waitFor(`document.activeElement?.getAttribute('aria-label')?.startsWith('Folder path')`, 'Save As folder picker did not receive focus');
  await cdp.waitFor(`typeof document.activeElement?.value === 'string' && document.activeElement.value.length > 0`, 'Save As picker did not finish initializing');
  const current = await cdp.evaluate(`document.activeElement.value`);
  if (typeof current !== 'string') throw new Error('Save As picker did not expose a destination path');
  const chosenTarget = target ?? current;
  if (target) {
    await cdp.replaceText(chosenTarget);
    await cdp.waitFor(`document.activeElement?.value === ${JSON.stringify(chosenTarget)}`, `Save As did not accept destination ${chosenTarget}`);
  }
  await cdp.evaluate(`Array.from(document.querySelectorAll('[role="button"]')).find(button => button.offsetParent !== null && button.textContent?.trim() === 'OK')?.click()`);
  if (confirmOverwrite) {
    await cdp.waitFor(`/already exists/i.test(document.activeElement?.getAttribute('aria-label') || '')`, 'overwrite confirmation did not appear');
    await cdp.evaluate(`Array.from(document.querySelectorAll('[role="button"]')).find(button => button.offsetParent !== null && button.textContent?.trim() === 'OK')?.click()`);
  }
  await operation;
  await cdp.waitFor(`!document.activeElement?.getAttribute('aria-label')?.startsWith('Folder path')`, 'Save As picker did not close');
  await settle();
  return vscode.window.activeTextEditor?.document.uri.fsPath ?? chosenTarget;
}
async function cancelSaveAs(): Promise<void> {
  const operation = vscode.commands.executeCommand('workbench.action.files.saveAs');
  await cdp.waitFor(`document.activeElement?.getAttribute('aria-label')?.startsWith('Folder path')`, 'Save As picker did not receive focus');
  await cdp.command('Input.dispatchKeyEvent', { type: 'keyDown', key: 'Escape', code: 'Escape' });
  await cdp.command('Input.dispatchKeyEvent', { type: 'keyUp', key: 'Escape', code: 'Escape' });
  await operation;
  await cdp.waitFor(`!document.activeElement?.getAttribute('aria-label')?.startsWith('Folder path')`, 'cancelled Save As picker did not close');
  await settle();
}
async function append(document: vscode.TextDocument, text: string): Promise<void> {
  const edit = new vscode.WorkspaceEdit();
  edit.insert(document.uri, document.lineAt(document.lineCount - 1).range.end, text);
  assert.equal(await vscode.workspace.applyEdit(edit), true);
}

export async function run(): Promise<void> {
  const extension = vscode.extensions.getExtension('bedit.bedit-vscode');
  assert.ok(extension, 'development extension is installed');
  bedit = await extension.activate() as BeditTestApi;
  cdp = await Cdp.connect();
  await vscode.workspace.getConfiguration('files').update('simpleDialog.enable', true, vscode.ConfigurationTarget.Global);

  const existing = await open('existing.txt');
  assert.equal(revisionCount(), 0, 'open creates no revision');
  await append(existing, 'changed\n');
  assert.equal(revisionCount(), 0, 'dirty creates no revision');
  assert.equal(await existing.save(), true);
  await settle();
  assert.equal(revisionCount(), 1, `successful changed save creates one revision; ${bedit.statusDetail()}`);
  assert.equal(await existing.save(), true);
  await settle();
  assert.equal(revisionCount(), 1, 'successful no-op save creates no revision');
  await append(existing, 'again\n');
  assert.equal(await existing.save(), true);
  await settle();
  assert.equal(revisionCount(), 2, 'repeated changed save creates one more revision');

  assert.deepEqual((await bedit.historyRecords()).map(row => row.revision), [2, 1]);
  await bedit.openRevision(1);
  assert.equal(vscode.window.activeTextEditor?.document.uri.scheme, 'bedit-history');
  assert.deepEqual(await bedit.historyRecords(), [], 'historical document clears live-file history');
  await vscode.window.showTextDocument(existing);
  assert.deepEqual((await bedit.historyRecords()).map(row => row.revision), [2, 1],
    'returning to the live file refreshes its history');
  await bedit.showDiff(2);
  assert.ok(vscode.window.tabGroups.activeTabGroup.activeTab?.input instanceof vscode.TabInputTextDiff);
  assert.deepEqual(await bedit.historyRecords(), [], 'diff editor clears live-file history');
  await vscode.commands.executeCommand('workbench.action.closeAllEditors');
  assert.deepEqual(await bedit.historyRecords(), [], 'no active editor clears live-file history');
  await vscode.window.showTextDocument(existing);

  const createdUri = vscode.Uri.file(join(workspace, 'created.txt'));
  const create = new vscode.WorkspaceEdit(); create.createFile(createdUri);
  assert.equal(await vscode.workspace.applyEdit(create), true);
  const created = await open('created.txt');
  await append(created, 'first\n');
  assert.equal(await created.save(), true);
  await settle();
  assert.equal(revisionCount(), 3, 'pre-create event preserves empty first-save preimage');

  const secondUri = vscode.Uri.file(join(workspace, 'second.txt'));
  const makeSecond = new vscode.WorkspaceEdit(); makeSecond.createFile(secondUri);
  assert.equal(await vscode.workspace.applyEdit(makeSecond), true);
  const second = await open('second.txt');
  await append(created, 'all-one\n'); await append(second, 'all-two\n');
  await vscode.commands.executeCommand('workbench.action.files.saveAll');
  await settle();
  assert.equal(revisionCount(), 5, 'Save All creates independent revisions');

  const renamedUri = vscode.Uri.file(join(workspace, 'renamed.txt'));
  const rename = new vscode.WorkspaceEdit(); rename.renameFile(secondUri, renamedUri);
  assert.equal(await vscode.workspace.applyEdit(rename), true); await settle();
  assert.equal(revisionCount(), 5, 'content-neutral rename creates no revision');
  const remove = new vscode.WorkspaceEdit(); remove.deleteFile(renamedUri);
  assert.equal(await vscode.workspace.applyEdit(remove), true); await settle();
  assert.equal(revisionCount(), 5, 'delete creates no tombstone revision');

  await vscode.commands.executeCommand('workbench.action.closeAllEditors'); await settle();
  assert.equal(revisionCount(), 5, 'close creates no synthetic revision');

  let untitledTarget: string;
  const lifecycle: string[] = [];
  let overwriteDestination = '';
  let overwriteOpenBytes: string | undefined;
  const events = [
    vscode.workspace.onWillSaveTextDocument(event => lifecycle.push(`willSave:${event.document.uri.scheme}:${event.document.uri.fsPath}`)),
    vscode.workspace.onDidSaveTextDocument(document => lifecycle.push(`didSave:${document.uri.scheme}:${document.uri.fsPath}`)),
    vscode.workspace.onWillCreateFiles(event => lifecycle.push(`willCreate:${event.files.map(uri => uri.fsPath).join(',')}`)),
    vscode.workspace.onDidCreateFiles(event => lifecycle.push(`didCreate:${event.files.map(uri => uri.fsPath).join(',')}`)),
    vscode.workspace.onDidOpenTextDocument(document => {
      lifecycle.push(`didOpen:${document.uri.scheme}:${document.uri.fsPath}`);
      if (document.uri.fsPath === overwriteDestination) overwriteOpenBytes = readFileSync(overwriteDestination, 'utf8');
    })
  ];
  const untitled = await vscode.workspace.openTextDocument({ content: 'untitled-save-as.txt\nuntitled bytes\n' });
  await vscode.window.showTextDocument(untitled); untitledTarget = await saveAs();
  assert.equal(revisionCount(), 6, 'untitled Save As to a new destination preserves an empty preimage');
  assert.ok(lifecycle.some(event => event === `willCreate:${untitledTarget}`), `untitled lifecycle: ${lifecycle.join('|')}`);
  assert.ok(lifecycle.some(event => event === `didSave:file:${untitledTarget}`), `untitled lifecycle: ${lifecycle.join('|')}`);

  lifecycle.length = 0;
  mkdirSync(join(workspace, 'save-as-new-destination'));
  const newDestination = join(workspace, 'save-as-new-destination', 'existing-save-as-new.txt');
  writeFileSync(join(workspace, 'existing-save-as-new.txt'), 'existing source\n');
  const saveAsSource = await open('existing-save-as-new.txt'); await append(saveAsSource, 'save as new\n');
  await saveAs(newDestination);
  assert.equal(revisionCount(), 7, 'existing file Save As to a new destination preserves an empty preimage');
  assert.ok(lifecycle.some(event => event === `willCreate:${newDestination}`), `new-destination lifecycle: ${lifecycle.join('|')}`);
  assert.ok(lifecycle.some(event => event === `didSave:file:${newDestination}`), `new-destination lifecycle: ${lifecycle.join('|')}`);

  lifecycle.length = 0;
  mkdirSync(join(workspace, 'overwrite-destination'));
  overwriteDestination = join(workspace, 'overwrite-destination', 'overwrite-target.txt');
  writeFileSync(overwriteDestination, 'destination preimage\n');
  await open(join('overwrite-destination', 'overwrite-target.txt'));
  writeFileSync(overwriteDestination, 'destination changed externally while open\n');
  writeFileSync(join(workspace, 'overwrite-target.txt'), 'overwrite source\n');
  const overwriteSource = await open('overwrite-target.txt'); await append(overwriteSource, 'overwrite bytes\n');
  const beforeOverwrite = revisionCount();
  await saveAs(overwriteDestination, true);
  assert.equal(readFileSync(overwriteDestination, 'utf8').includes('overwrite bytes'), true);
  assert.equal(revisionCount(), beforeOverwrite + 1, 'overwrite Save As publishes one revision from the captured destination preimage');
  assert.ok(backupContents().includes('destination changed externally while open\n'), 'overwrite backup is not the immediate externally changed destination preimage');
  assert.match(bedit.statusDetail(), /revision/);
  assert.equal(lifecycle.some(event => event === `willCreate:${overwriteDestination}`), false, `overwrite lifecycle: ${lifecycle.join('|')}`);

  writeFileSync(join(workspace, 'repeat-source.txt'), 'repeat source\n');
  const repeatSource = await open('repeat-source.txt'); await append(repeatSource, 'repeat overwrite\n');
  const repeatedPreimage = readFileSync(overwriteDestination, 'utf8');
  const beforeRepeated = revisionCount();
  await saveAs(overwriteDestination, true);
  assert.equal(revisionCount(), beforeRepeated + 1, 'repeated overwrite Save As publishes exactly once');
  assert.ok(backupContents().includes(repeatedPreimage), 'repeated overwrite did not preserve its immediate destination preimage');

  const untitledOverwrite = await vscode.workspace.openTextDocument({ content: 'untitled existing-destination overwrite\n' });
  await vscode.window.showTextDocument(untitledOverwrite);
  const untitledExistingPreimage = readFileSync(overwriteDestination, 'utf8');
  const beforeUntitledExisting = revisionCount();
  await saveAs(overwriteDestination, true);
  assert.equal(revisionCount(), beforeUntitledExisting + 1, 'untitled overwrite to an existing destination publishes exactly once');
  assert.ok(backupContents().includes(untitledExistingPreimage), 'untitled overwrite did not preserve the immediate existing-destination preimage');

  writeFileSync(join(workspace, 'cancel-source.txt'), 'cancel source\n');
  const cancelSource = await open('cancel-source.txt'); await append(cancelSource, 'dirty\n');
  const beforeCancel = revisionCount(); lifecycle.length = 0;
  await cancelSaveAs();
  assert.equal(revisionCount(), beforeCancel, 'cancelled Save As publishes nothing');
  assert.equal(lifecycle.some(event => event.startsWith('willSave:')), false, `cancelled lifecycle: ${lifecycle.join('|')}`);

  writeFileSync(join(workspace, 'raced-source.txt'), 'raced source\n');
  const racedSource = await open('raced-source.txt'); await append(racedSource, 'raced overwrite\n');
  const mutateDuringPreparation = vscode.workspace.onWillSaveTextDocument(event => {
    if (event.document.uri.fsPath === overwriteDestination) writeFileSync(overwriteDestination, 'changed after preparation\n');
  });
  const beforeRaced = revisionCount();
  await saveAs(overwriteDestination, true);
  await settle(); mutateDuringPreparation.dispose();
  assert.equal(revisionCount(), beforeRaced, 'destination mutation after preparation must fail closed');
  assert.equal(readFileSync(overwriteDestination, 'utf8'), 'changed after preparation\n', 'VS Code must not overwrite a destination changed after preparation');

  const sameA = join(workspace, 'same-a', 'shared.txt');
  const sameB = join(workspace, 'same-b', 'shared.txt');
  mkdirSync(join(workspace, 'same-a')); mkdirSync(join(workspace, 'same-b'));
  writeFileSync(sameA, 'a\n'); writeFileSync(sameB, 'b\n');
  const documentA = await open(join('same-a', 'shared.txt'));
  await append(documentA, 'a-one\n'); assert.equal(await documentA.save(), true); await settle();
  assert.deepEqual((await bedit.historyRecords()).map(row => row.revision), [1]);
  const documentB = await open(join('same-b', 'shared.txt'));
  await append(documentB, 'b-one\n'); assert.equal(await documentB.save(), true); await settle();
  await append(documentB, 'b-two\n'); assert.equal(await documentB.save(), true); await settle();
  assert.deepEqual((await bedit.historyRecords()).map(row => row.revision), [2, 1],
    'switching same-basename files selects the active canonical path');
  await bedit.openRevision(1);
  assert.deepEqual(await bedit.historyRecords(), [], 'file A -> file B -> historical document clears history');
  await vscode.window.showTextDocument(documentA);
  assert.deepEqual((await bedit.historyRecords()).map(row => row.revision), [1],
    'returning to the original same-basename live file refreshes its history');
  for (const event of events) event.dispose();
  cdp.dispose();
}
