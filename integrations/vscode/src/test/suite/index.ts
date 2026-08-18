import assert from 'node:assert/strict';
import { existsSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import * as vscode from 'vscode';

const delay = (ms = 150): Promise<void> => new Promise(resolve => setTimeout(resolve, ms));
const root = process.env.BEDIT_EDH_ROOT!;
const workspace = join(root, 'workspace');
const access = join(process.env.BEDIT_HOME!, 'access');

function revisionCount(): number { return existsSync(access) ? readdirSync(access).filter(name => name.endsWith('::_::a')).length : 0; }
async function open(name: string): Promise<vscode.TextDocument> {
  const document = await vscode.workspace.openTextDocument(vscode.Uri.file(join(workspace, name)));
  await vscode.window.showTextDocument(document);
  await delay();
  return document;
}
async function append(document: vscode.TextDocument, text: string): Promise<void> {
  const edit = new vscode.WorkspaceEdit();
  edit.insert(document.uri, document.lineAt(document.lineCount - 1).range.end, text);
  assert.equal(await vscode.workspace.applyEdit(edit), true);
}

export async function run(): Promise<void> {
  const extension = vscode.extensions.getExtension('bedit.bedit-vscode');
  assert.ok(extension, 'development extension is installed');
  await extension.activate();

  const existing = await open('existing.txt');
  assert.equal(revisionCount(), 0, 'open creates no revision');
  await append(existing, 'changed\n');
  assert.equal(revisionCount(), 0, 'dirty creates no revision');
  assert.equal(await existing.save(), true);
  await delay();
  assert.equal(revisionCount(), 1, 'successful changed save creates one revision');
  assert.equal(await existing.save(), true);
  await delay();
  assert.equal(revisionCount(), 1, 'successful no-op save creates no revision');
  await append(existing, 'again\n');
  assert.equal(await existing.save(), true);
  await delay();
  assert.equal(revisionCount(), 2, 'repeated changed save creates one more revision');

  const createdUri = vscode.Uri.file(join(workspace, 'created.txt'));
  const create = new vscode.WorkspaceEdit(); create.createFile(createdUri);
  assert.equal(await vscode.workspace.applyEdit(create), true);
  const created = await open('created.txt');
  await append(created, 'first\n');
  assert.equal(await created.save(), true);
  await delay();
  assert.equal(revisionCount(), 3, 'pre-create event preserves empty first-save preimage');

  const secondUri = vscode.Uri.file(join(workspace, 'second.txt'));
  const makeSecond = new vscode.WorkspaceEdit(); makeSecond.createFile(secondUri);
  assert.equal(await vscode.workspace.applyEdit(makeSecond), true);
  const second = await open('second.txt');
  await append(created, 'all-one\n'); await append(second, 'all-two\n');
  await vscode.commands.executeCommand('workbench.action.files.saveAll');
  await delay(300);
  assert.equal(revisionCount(), 5, 'Save All creates independent revisions');

  const renamedUri = vscode.Uri.file(join(workspace, 'renamed.txt'));
  const rename = new vscode.WorkspaceEdit(); rename.renameFile(secondUri, renamedUri);
  assert.equal(await vscode.workspace.applyEdit(rename), true); await delay();
  assert.equal(revisionCount(), 5, 'content-neutral rename creates no revision');
  const remove = new vscode.WorkspaceEdit(); remove.deleteFile(renamedUri);
  assert.equal(await vscode.workspace.applyEdit(remove), true); await delay();
  assert.equal(revisionCount(), 5, 'delete creates no tombstone revision');

  await vscode.commands.executeCommand('workbench.action.closeAllEditors'); await delay();
  assert.equal(revisionCount(), 5, 'close creates no synthetic revision');
}
