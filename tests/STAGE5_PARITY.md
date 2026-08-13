# Stage 5 mutating parity matrix

`tests/stage5_parity.sh` creates isolated legacy repositories and exercises the
active Perl CLI before comparing the Rust CLI. Volatile access timestamps are not
compared; revision numbers, rendered bytes, streams, exit codes, tags, editor
labels, and legacy paths are deterministic.

| Area | Covered contract |
| --- | --- |
| Tag | latest and explicit revision, whitespace and multiword tags, replacement, duplicate names, invalid/missing/untracked/malformed inputs, write failure, plain redirected output, Perl readback of Rust tags |
| Restore | backup, rendered, and diff modes; backup-only and backup-plus-diff targets; invalid revisions and usage; strict local-first; post-restore content/history |
| Goto | historical/latest tags, missing and duplicate tags, backup-only target, strict local-first, post-goto content/history |
| Safety | divergent live state captured before restore/goto, normal backup-plus-diff capture, warned backup-only fallback when `diff(1)` fails, fail-closed preservation and target-write failures |
| Interop | Rust mutates a Perl-compatible repository; Perl history/get observe Rust tags and revisions; Rust renders the new revisions |

## Intentional safety divergence

Legacy Perl may save drift as backup-only without first attempting a normal diff,
and its post-restore backup/diff pairing can fail to render the state it claims to
represent. Stage 5 intentionally rejects those details. Rust follows the approved
Observe → preserve → never silently lose → explain rule: drift is published first,
diff failure falls back to a warned backup-only revision, preservation failure
leaves the live file untouched, and every successful restore/goto publishes a new
revision whose rendered bytes equal the resulting live file.

Publication spans the live filesystem and the legacy multi-file repository, so a
single cross-filesystem atomic transaction is impossible. Rust stages repository
artifacts and writes the live file through a same-directory temporary file. A
successful defensive capture always precedes destructive publication.
