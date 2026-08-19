import assert from 'node:assert/strict';
import { chmodSync, mkdirSync, mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { discoverExecutable } from '../../discovery';

function executable(path: string): string { writeFileSync(path, '#!/bin/sh\n'); chmodSync(path, 0o700); return path; }
function fixture() { const root = mkdtempSync(join(tmpdir(), 'bedit-discovery-')); const home = join(root, 'home'); mkdirSync(home); return { root, home }; }

test('absolute global override wins and workspace override is ignored', () => {
  const { root, home } = fixture(); const global = executable(join(root, 'global')); const workspace = executable(join(root, 'workspace'));
  assert.equal(discoverExecutable({ globalOverride: global, workspaceOverride: workspace, home, path: '' }).path, global);
  assert.equal(discoverExecutable({ workspaceOverride: workspace, home, path: '' }).path, undefined);
});

test('relative, missing, and non-executable overrides fail closed without fallback', () => {
  const { root, home } = fixture(); const plain = join(root, 'plain'); writeFileSync(plain, 'x');
  for (const override of ['relative/bedit-ide', join(root, 'missing'), plain]) {
    const result = discoverExecutable({ globalOverride: override, home, path: '/usr/bin' });
    assert.equal(result.path, undefined); assert.match(result.error ?? '', /absolute|not found|executable/);
  }
});

test('known user and system install locations precede PATH', () => {
  const { root, home } = fixture(); mkdirSync(join(home, '.local', 'bin'), { recursive: true }); const user = executable(join(home, '.local', 'bin', 'bedit-ide'));
  const pathDir = join(root, 'path'); mkdirSync(pathDir); executable(join(pathDir, 'bedit-ide'));
  assert.equal(discoverExecutable({ home, path: pathDir }).path, user);
  assert.equal(discoverExecutable({ home: join(root, 'empty-home'), systemLocations: [join(pathDir, 'bedit-ide')], path: '' }).source, 'system');
});

test('PATH lookup accepts only absolute directories and executable regular files', () => {
  const { root, home } = fixture(); const pathDir = join(root, 'path'); mkdirSync(pathDir); const found = executable(join(pathDir, 'bedit-ide'));
  assert.equal(discoverExecutable({ home, systemLocations: [], path: `relative:${pathDir}` }).path, found);
});
