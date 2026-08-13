# Bedit compatibility contract

Legacy-format fixtures and the handover documents define the compatibility baseline.
The defensive-preservation rule is an approved safety correction: a failed diff
must create a backup-only revision containing the changed live file and print a
`bedit: warning:` message.

## Revision invariant

- A normal editor revision stores the pre-save baseline as `backup` and a unified
  diff from that baseline to the saved state.
- Rendering `backup + diff` must reproduce the saved state.
- A backup-only revision has no diff and its backup is the complete represented
  state.
- Access records contain epoch, display timestamp, absolute file path, and editor,
  separated by tabs.

## CLI modes frozen for migration

| Family | Modes |
| --- | --- |
| Get | `-g`/`-gb` backup, `-gd` diff, `-gbd` rendered |
| Restore | `-r`/`-rb` backup, `-rd` diff application, `-rbd` rendered |
| Inspect | `-h`, `-s`, `-w`, `-d`, `-ls`, `-lsf`, `-lsu`, `-lsg` |
| Semantic checkpoints | `-tag`, `-goto` |

## Filename resolution by command family

- State-specific commands are strictly local-first: get and diff now, plus tag,
  restore, and goto when Stage 5 is implemented. A relative filename resolves only
  to the current-directory file and must already be tracked; it never falls back to
  a same-basename repository file elsewhere.
- Discovery commands where and search may return same-basename files from multiple
  repository directories.
- History is hybrid: the current-directory match is primary and same-basename
  repository files elsewhere may additionally appear as `other /path/file`.
- Multiple operands after `-ls` preserve the accepted behavior and request a
  global listing (including ordinary shell expansion of `*`).

Editor wrappers pass the original argument vector unchanged to the selected
editor; their separate target discovery must not consume or rewrite editor
arguments.

Dynamic in-editor file discovery is explicitly outside the Rust parity baseline.

## Stage 4 deterministic normalisations

- Unified-diff file timestamps and process-specific temporary render paths are
  removed before deterministic comparison; labels and payload lines remain exact.
- Legacy `-lsu` has no comparator tie-breaker after user, epoch, and display path,
  so tied rows inherit filesystem `readdir` order. Parity compares only those data
  rows as a sorted multiset while keeping the header and every field exact.
