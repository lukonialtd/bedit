import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmodSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import * as vscode from 'vscode';

interface Api {
  whenIdle(): Promise<void>;
  diagnostics(): { executable?: string; protocol?: number; beditVersion?: string; protection?: string };
  historyRecords(): Promise<Array<{ revision:number; editor:string }>>;
  openRevision(revision:number): Promise<void>;
  showDiff(revision:number): Promise<void>;
  restoreRevision(revision:number): Promise<void>;
}
function runCli(home: string, path: string, value: string, marker: string): void {
  const editor = join(home, `editor-${marker}`); writeFileSync(editor, `#!/bin/sh\nprintf '${value}\\n' > "$1"\n`); chmodSync(editor, 0o700);
  const result = spawnSync(join(home,'.local','bin','bvi'), [path], { env: { ...process.env, HOME:home, PATH:'/usr/bin:/bin', BEDIT_EDITOR:editor, BEDIT_SPLASH_MS:'0' }, encoding:'utf8' });
  assert.equal(result.status, 0, result.stderr);
}
function editors(home: string): string[] {
  const access=join(home,'bedit','access'); return readdirSync(access).filter(name=>name.endsWith('::_::a')).map(name=>readFileSync(join(access,name),'utf8').trim().split('\t')[3]);
}

export async function run(): Promise<void> {
  const root=process.env.BEDIT_PRODUCT_ROOT!; const home=process.env.BEDIT_PRODUCT_HOME!; const workspace=join(root,'workspace'); mkdirSync(workspace,{recursive:true});
  const path=join(workspace,'shared.txt'); writeFileSync(path,'base\n');
  runCli(home,path,'cli-one','one');
  const extension=vscode.extensions.getExtension('bedit.bedit-vscode'); assert.ok(extension,'packaged Bedit extension is not installed');
  const api=await extension.activate() as Api; await api.whenIdle();
  const diagnostics=api.diagnostics(); assert.equal(diagnostics.protocol,1); assert.equal(diagnostics.beditVersion,'0.1.1');
  assert.match(diagnostics.executable ?? '', new RegExp(`^${join(home,'.local','libexec','bedit','versions').replace(/[.*+?^${}()|[\]\\]/g,'\\$&')}/.+/bedit-ide$`));
  const document=await vscode.workspace.openTextDocument(vscode.Uri.file(path)); await vscode.window.showTextDocument(document); await api.whenIdle();
  const edit=new vscode.WorkspaceEdit(); edit.insert(document.uri,document.lineAt(document.lineCount-1).range.end,'vscode-two\n'); assert.equal(await vscode.workspace.applyEdit(edit),true); assert.equal(await document.save(),true); await api.whenIdle();
  runCli(home,path,'cli-three','three');
  assert.deepEqual(editors(home),['vi','vscode','vi']);
  const bedit=join(home,'.local','bin','bedit');
  for (const [revision,text] of [[1,'cli-one'],[2,'cli-one\nvscode-two'],[3,'cli-three']] as const) {
    const result=spawnSync(bedit,['-gbd',path,String(revision)],{env:{...process.env,HOME:home,PATH:'/usr/bin:/bin'},encoding:'utf8'}); assert.equal(result.status,0,result.stderr); assert.match(result.stdout,new RegExp(text.replace('\n','[\\s\\S]*')));
  }
  assert.deepEqual((await api.historyRecords()).map(row=>[row.revision,row.editor]), [[3,'vi'],[2,'vscode'],[1,'vi']]);
  await api.openRevision(1); assert.equal(vscode.window.activeTextEditor?.document.uri.scheme,'bedit-history'); assert.equal(vscode.window.activeTextEditor?.document.isDirty,false); assert.match(vscode.window.activeTextEditor?.document.getText() ?? '',/cli-one/);
  await vscode.window.showTextDocument(document); await api.historyRecords();
  await api.showDiff(2); assert.ok(vscode.window.tabGroups.activeTabGroup.activeTab?.label.includes('↔'));
  await vscode.window.showTextDocument(document); await api.historyRecords();
  await api.restoreRevision(1); assert.equal(readFileSync(path,'utf8'),'cli-one\n');
  assert.deepEqual(editors(home),['vi','vscode','vi','vscode-restore']);
  await vscode.commands.executeCommand('workbench.action.closeActiveEditor');
  const rapid=await vscode.workspace.openTextDocument(vscode.Uri.file(path)); await vscode.window.showTextDocument(rapid); await api.whenIdle();
  for (const value of ['rapid-one','rapid-two','rapid-three']) {
    const change=new vscode.WorkspaceEdit(); change.insert(rapid.uri,rapid.lineAt(rapid.lineCount-1).range.end,`${value}\n`);
    assert.equal(await vscode.workspace.applyEdit(change),true); assert.equal(await rapid.save(),true); await api.whenIdle();
  }
  assert.deepEqual(editors(home),['vi','vscode','vi','vscode-restore','vscode','vscode','vscode']);
  await vscode.commands.executeCommand('bedit.restartIntegration'); await api.whenIdle();
  assert.match(String(api.diagnostics().protection),/shared\.txt|integration ready|revision/);
}
