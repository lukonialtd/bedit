import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { downloadAndUnzipVSCode, resolveCliArgsFromVSCodeExecutablePath, runTests } from '@vscode/test-electron';

async function main(): Promise<void> {
  const productRoot = process.env.BEDIT_PRODUCT_ROOT!;
  const home = process.env.HOME!;
  const vscodeExecutablePath = process.env.BEDIT_VSCODE_EXECUTABLE ?? await downloadAndUnzipVSCode('1.134.0');
  const extensions = join(productRoot, 'extensions'); const userData = join(productRoot, 'user-data');
  mkdirSync(extensions); mkdirSync(userData);
  const [cli, ...cliArgs] = resolveCliArgsFromVSCodeExecutablePath(vscodeExecutablePath);
  const vsix = resolve(__dirname, '../../../dist/bedit-vscode-0.1.1.vsix');
  const install = spawnSync(cli, [...cliArgs, '--user-data-dir', userData, '--extensions-dir', extensions, '--install-extension', vsix, '--force'], { encoding: 'utf8' });
  if (install.status !== 0) throw new Error(`VSIX installation failed: ${install.stdout}\n${install.stderr}`);
  const driver = mkdtempSync(join(tmpdir(), 'bedit-product-driver-'));
  writeFileSync(join(driver, 'package.json'), JSON.stringify({ name:'bedit-product-driver',displayName:'Bedit Product Driver',version:'0.0.1',publisher:'bedit-test',engines:{vscode:'^1.125.0'},main:'extension.js',activationEvents:['*'] }));
  writeFileSync(join(driver, 'extension.js'), 'exports.activate=()=>{};');
  process.env.BEDIT_PRODUCT_EXTENSIONS = extensions;
  process.env.BEDIT_PRODUCT_USER_DATA = userData;
  process.env.BEDIT_PRODUCT_HOME = home;
  await runTests({
    vscodeExecutablePath,
    extensionDevelopmentPath: driver,
    extensionTestsPath: resolve(__dirname, './suite'),
    launchArgs: [join(productRoot, 'workspace'), '--extensions-dir', extensions, '--user-data-dir', userData, '--skip-welcome', '--skip-release-notes', '--disable-workspace-trust']
  });
}
main().catch(error => { console.error(error); process.exit(1); });
