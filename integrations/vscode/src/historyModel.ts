export interface ActiveEditorIdentity {
  scheme?: string;
  fsPath?: string;
  isDiff: boolean;
}

export function eligibleHistoryPath(active: ActiveEditorIdentity): string | undefined {
  if (active.isDiff || active.scheme !== 'file' || !active.fsPath) return undefined;
  return active.fsPath;
}

export function previousRevision(revision: number): number | undefined {
  return Number.isSafeInteger(revision) && revision > 1 ? revision - 1 : undefined;
}
