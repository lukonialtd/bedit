import { mkdtempSync, mkdirSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { runTests } from '@vscode/test-electron';

async function main(): Promise<void> {
  const extensionDevelopmentPath = resolve(__dirname, '../../');
  const extensionTestsPath = resolve(__dirname, './suite/index');
  const root = mkdtempSync(join(tmpdir(), 'bedit-vscode-edh-'));
  const workspace = join(root, 'workspace');
  const home = join(root, 'home');
  mkdirSync(workspace); mkdirSync(home);
  writeFileSync(join(workspace, 'existing.txt'), 'before\n');
  process.env.BEDIT_EDH_ROOT = root;
  process.env.BEDIT_HOME = join(home, 'bedit');
  process.env.HOME = home;
  process.env.PATH = `${resolve(extensionDevelopmentPath, '../../target/debug')}:${process.env.PATH ?? ''}`;
  await runTests({
    extensionDevelopmentPath,
    extensionTestsPath,
    launchArgs: [workspace, '--skip-welcome', '--skip-release-notes', '--disable-workspace-trust']
  });
}

main().catch(error => { console.error(error); process.exit(1); });
