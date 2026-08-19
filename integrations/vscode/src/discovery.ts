import { accessSync, constants, realpathSync, statSync } from 'node:fs';
import { delimiter, isAbsolute, join } from 'node:path';

export type ExecutableSource = 'override' | 'user' | 'system' | 'path';
export interface DiscoveryInput {
  globalOverride?: string;
  workspaceOverride?: string;
  home?: string;
  path?: string;
  systemLocations?: string[];
}
export interface DiscoveryResult { path?: string; source?: ExecutableSource; error?: string }

function validate(candidate: string): string {
  if (!isAbsolute(candidate)) throw new Error(`Bedit executable path must be absolute: ${candidate}`);
  let resolved: string;
  try { resolved = realpathSync(candidate); }
  catch { throw new Error(`Bedit executable was not found: ${candidate}`); }
  let regular = false;
  try { regular = statSync(resolved).isFile(); accessSync(resolved, constants.X_OK); }
  catch { throw new Error(`Bedit executable is not executable: ${candidate}`); }
  if (!regular) throw new Error(`Bedit executable is not a regular file: ${candidate}`);
  return resolved;
}

export function discoverExecutable(input: DiscoveryInput): DiscoveryResult {
  // Workspace values are intentionally not consulted. An explicit value is a
  // user/global trust decision and invalid explicit values fail closed.
  if (input.globalOverride !== undefined && input.globalOverride !== '') {
    try { return { path: validate(input.globalOverride), source: 'override' }; }
    catch (error) { return { error: error instanceof Error ? error.message : String(error) }; }
  }
  const candidates: Array<[ExecutableSource, string]> = [];
  if (input.home && isAbsolute(input.home)) candidates.push(['user', join(input.home, '.local', 'bin', 'bedit-ide')]);
  for (const candidate of input.systemLocations ?? ['/usr/local/bin/bedit-ide']) candidates.push(['system', candidate]);
  for (const directory of (input.path ?? '').split(delimiter)) {
    if (directory && isAbsolute(directory)) candidates.push(['path', join(directory, 'bedit-ide')]);
  }
  for (const [source, candidate] of candidates) {
    try { return { path: validate(candidate), source }; } catch { /* continue */ }
  }
  return { error: 'Local bedit-ide executable was not found in installed locations or PATH.' };
}
