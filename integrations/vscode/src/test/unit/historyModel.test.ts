import assert from 'node:assert/strict';
import test from 'node:test';
import { eligibleHistoryPath, previousRevision } from '../../historyModel';

const live = (fsPath: string) => ({ scheme: 'file', fsPath, isDiff: false });

test('history follows only the currently eligible live local file', () => {
  const fileA = '/workspace/a/shared.txt';
  const fileB = '/workspace/b/shared.txt';

  assert.equal(eligibleHistoryPath(live(fileA)), fileA);
  assert.equal(eligibleHistoryPath({ scheme: 'bedit-history', fsPath: '', isDiff: false }), undefined,
    'real file -> historical document clears history');
  assert.equal(eligibleHistoryPath({ scheme: 'file', fsPath: fileA, isDiff: true }), undefined,
    'real file -> diff editor clears history even when its active side is a file');
  assert.equal(eligibleHistoryPath({ isDiff: false }), undefined,
    'real file -> no active editor clears history');

  assert.equal(eligibleHistoryPath(live(fileA)), fileA);
  assert.equal(eligibleHistoryPath(live(fileB)), fileB,
    'same basenames in different directories retain distinct canonical paths');
  assert.equal(eligibleHistoryPath({ scheme: 'bedit-history', isDiff: false }), undefined,
    'file A -> file B -> historical document does not retain file B');
  assert.equal(eligibleHistoryPath(live(fileA)), fileA,
    'returning to the original live file refreshes its identity');
});

test('diff predecessor is exact and independent of loaded pages or editor kind', () => {
  assert.equal(previousRevision(2), 1, 'revision 2 uses revision 1');
  assert.equal(previousRevision(57), 56, 'middle revision uses its immediate predecessor');
  assert.equal(previousRevision(105), 104, 'newest revision in 100+ history uses its predecessor');
  assert.equal(previousRevision(101), 100, 'predecessor crossing a 100-row page boundary is exact');
  assert.equal(previousRevision(1), undefined, 'first revision has deterministic no-previous behavior');

  const mixedEditors = new Map([[1, 'vi'], [2, 'vscode'], [3, 'vi'], [4, 'vscode']]);
  assert.equal(mixedEditors.get(previousRevision(4)!), 'vi',
    'mixed CLI/VS Code history does not affect canonical predecessor identity');
});
