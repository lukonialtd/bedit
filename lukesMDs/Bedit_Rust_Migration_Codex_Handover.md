# Bedit — Rust Migration & Codex Handover

## Mission

Bedit is a transparent safety/versioning layer around ordinary command-line editors.

The user should continue using familiar editors:

```bash
bvi file
bed file
bnano file
bpico file
bemacs file
```

Bedit observes edits and saves, automatically keeps historical revisions, and provides backup, diff, history, search, restore, tagging and time-travel-like recovery.

Core philosophy:

> Observe → preserve → never silently lose → explain.

The user should not need to remember to commit, checkpoint or snapshot.

Long-term objective:

> If a real user file is edited through a bedit editor wrapper, bedit should protect it automatically.

Linux is the primary platform, especially servers, VPSs and cloud hosts. macOS matters. Windows command-line editor support is low priority.

## Current State

The accumulated Perl prototype is now the behavioural reference implementation.

Immediately before this handover:

- dynamic in-editor FD discovery was rolled back;
- `bvi` works and creates revisions;
- `bed` works and creates revisions;
- explicit editor arguments/files are protected;
- save polling works;
- final-flush behaviour exists;
- history/get/diff/restore/search/tag/goto exist;
- directory-scoped `-ls` exists;
- the smoke suite completes with `[smoke] complete`;
- Vim runtime files are no longer spuriously captured.

Do not regress this baseline.

## New Canonical Workspace

Dedicated Unix account:

```text
bedit
```

Canonical project:

```text
/opt/bedit
```

`/opt/bedit` should be owned by `bedit:bedit` and use Git.

The old development/reference tree is:

```text
/root/bedit-suite-v10
```

Do not casually delete it.

Before development Codex must inspect:

```bash
cd /opt/bedit
git status --short
git log --oneline -5
find . -maxdepth 2 -type f | sort
```

Also inspect actual command resolution before installing anything:

```bash
command -v bedit bvi bed bnano bpico bemacs
type -a bedit bvi bed bnano bpico bemacs
```

Old `/root/bin` entry points are being removed deliberately so stale Perl commands cannot accidentally win later.

## Rust Migration Mission

Move implementation to Rust.

Do not redesign the product during the port.

Sequence:

1. Read the Perl implementation and smoke suite.
2. Document observable CLI behaviour.
3. Turn current behaviour into a strong compatibility/conformance test suite.
4. Design clean Rust crate/module boundaries.
5. Implement Rust behind those tests.
6. Keep Perl available as the reference while parity is incomplete.
7. Reach behavioural parity.
8. Only then retire Perl.
9. After parity, retry advanced dynamic in-editor file discovery.

Do not do a blind line-by-line translation.

## Editor Wrappers

User-facing wrappers:

```text
bvi    → vi
bed    → ed
bnano  → nano
bpico  → pico
bemacs → emacs
```

Critical invariant:

> Pass 100% of editor arguments through to the real editor.

The wrapper is not an alternate parser for Vim/Nano/etc.

If `vi -ls` gives a Vim error, `bvi -ls` should let Vim give the same error.

Preserve real interactive behaviour:

```text
stdin
stdout
stderr
TTY
signals
terminal modes
exit status
```

Multiple files must work.

If five files are edited, bedit must independently protect all five.

## Save Watcher

The Perl prototype can detect saves while the editor remains open.

Example:

```bash
bvi a.txt
```

Inside Vim:

```vim
:w
```

should create a revision without exiting Vim.

A later `:w` may create another revision.

For every tracked file:

1. establish baseline;
2. watch while editor runs;
3. detect stable change;
4. store revision;
5. update baseline after committed save;
6. continue watching;
7. perform final flush when editor exits.

Normal polling target was approximately 20 ms.

Very fast robotic Vim `-c` save sequences may collapse multiple writes into fewer observed revisions. That is acceptable. Human editing is the product requirement. Do not add editor-specific hacks merely to satisfy unrealistic timing tests.

## Defensive Preservation

This is a major product requirement.

Normal successful revision:

```text
backup + diff
```

If diff generation fails:

```text
backup only
```

and clearly tell the user, e.g.:

```text
bedit: warning: diff failed for a.txt; saved backup-only revision 13
```

General rule:

> If bedit can safely preserve something useful, preserve it instead of silently preserving nothing.

Never silently lose a changed file because a secondary operation failed.

## Restore Safety

Restore must preserve unrecorded live state.

Example:

```text
latest repository revision = 15
filesystem differs from rendered rev 15
user restores rev 7
```

Desired:

```text
REV 16 = current live filesystem state, backup-only/sync capture
REV 17 = restored rev 7 state
```

The state the user was about to overwrite remains recoverable.

## File Resolution

Relative filenames are contextual and local-first.

If current directory contains `a.txt`:

```bash
bedit -g a.txt
bedit -d a.txt 2
bedit -r a.txt 2
bedit -tag a.txt "this worked"
bedit -goto a.txt "this worked"
```

must operate on that local file, not another `a.txt` elsewhere.

If the relative file does not exist locally:

```text
bedit: There is no a.txt in this directory. Either use fully qualified file names or goto the dir and try again.
```

If useful similarly named repo files exist, list them.

If the file exists locally but is not tracked:

```text
bedit: File a.txt does not exist in the bedit repo. To add it to the repo, open it in an editor.
```

Absolute paths resolve exactly.

## Revision Data

The historical repository has areas such as:

```text
access/
backups/
edits/
dirs/
tags/
```

Inspect the implementation before freezing the Rust on-disk format.

A normal edit historically has logical records:

```text
access
backup
diff
```

Some revisions intentionally have no diff.

The Rust migration must first preserve behaviour. Durable-format redesign, if any, needs an explicit migration decision.

## History

Example:

```bash
bedit -h a.txt
```

Columns:

```text
REV
FILE
WHEN
EDITOR
USER
TAG
```

If local `a.txt` exists, its revisions appear first. Same-basename files elsewhere may appear below as `other /path/a.txt`.

Newest/current information should be visually prominent.

## Get

Current family includes forms around:

```bash
bedit -g FILE [REV]
bedit -g[b|d] FILE [REV]
```

Representations include backup, diff and rendered state.

Inspect current help/tests for exact flag semantics.

Human output includes useful `FILE:`, `REV:` and `TYPE:` headings.

## Diff

Required:

```bash
bedit -d FILE REV
bedit -d FILE REV1 REV2
```

Single revision means:

> compare rendered historical revision against the current filesystem file.

Two revisions means compare historical states.

Diff colour is important:

- additions green;
- deletions red;
- headers/hunks contrasting.

Do not emit unwanted ANSI codes into redirected output.

## Search

Forms:

```bash
bedit -s TERM
bedit -s FILE TERM
```

Search historical repository content and group useful output by file/revision/type.

Colour search matches and headings appropriately.

## Tags

Examples:

```bash
bedit -tag a.txt "this worked"
bedit -tag a.txt 7 "before refactor"
```

Without explicit revision, tag latest resolved revision.

Tags are deliberately human semantic checkpoints:

```text
this worked
known good
before migration
```

## Goto

Example:

```bash
bedit -goto a.txt "this worked"
```

Restore the tagged state and record the result as a new revision.

Goto is history-preserving, not destructive.

## `-ls`

Desired filesystem-like scope:

```bash
bedit -ls
```

Only current directory.

If current directory is `/blah/a` and tracked file is `/blah/a/j.txt`, display:

```text
j.txt
```

not:

```text
/blah/a/j.txt
```

Explicit directory:

```bash
bedit -ls /some/dir
```

Explicit current directory:

```bash
bedit -ls .
```

Global/all-repository intent:

```bash
bedit -ls *
```

Remember shell glob expansion when designing canonical global syntax.

Presentation modifiers remain orthogonal:

```bash
bedit -lsf .
bedit -lsu /tmp
bedit -lsg *
```

Existing meanings:

```text
-lsf file sorting
-lsu user sorting
-lsg grouped view
```

Keep output narrow and phone-friendly.

## Colour

Colour should appear throughout human-facing output where it improves scanning:

- headings;
- current/latest rows;
- paths;
- revisions;
- tags;
- search matches;
- warnings;
- errors;
- diffs;
- grouped listings.

Avoid decorative noise.

TTY output should normally be coloured.

Piped/redirected output should normally be plain unless explicitly forced, e.g. an environment control equivalent to `BEDIT_COLOR=1`.

## Message Prefix

Human bedit/shim status and errors should start:

```text
bedit:
```

Examples:

```text
bedit: accessed and edited a.txt, revision 5
bedit: accessed but didn't edit a.txt, revision 4
bedit: warning: diff failed; saved backup-only revision 8
```

Raw diff payloads are naturally exempt.

## Exclusions

Preserve current exclusions.

Never accidentally version:

- bedit's own repository;
- watcher temporary/baseline files;
- editor swap/temp files;
- configured excluded files/logs.

## Deferred Feature: Dynamic In-Editor File Discovery

This is what we attempted immediately before rollback.

Desired scenario:

```bash
bvi a.txt
```

Then inside Vim:

```vim
:e b.txt
```

User edits and saves `b.txt`.

Ideal behaviour: bedit discovers `b.txt`, establishes a baseline and protects subsequent saves despite `b.txt` not being on the original command line.

### Linux approach

Inspect:

```text
/proc/<editor-pid>/fd/*
```

while editor is running.

### macOS

Possible fallback:

```bash
lsof -p <editor-pid>
```

### Process architecture

The old wrapper often used blocking:

```perl
system($editor, @editor_args);
```

For PID-aware discovery the proposed model was:

```text
wrapper parent
  ├── editor child → exec real editor
  └── watcher child
        ├── knows editor PID
        ├── polls explicitly tracked files
        ├── inspects editor FDs
        └── adds legitimate newly discovered files
```

The watcher is still required because save polling must continue while the editor is open.

### Why first attempt was rolled back

It captured Vim runtime files:

```text
vimrc
syntax.vim
synload.vim
syncolor.vim
filetype.vim
netrwPlugin.vim
```

It also introduced a Perl warning:

```text
"my" variable $editor_pid masks earlier declaration in same scope
```

The experiment destabilised otherwise working wrappers and was rolled back.

### Filtering required before Rust retry

Reject at least:

- bedit repo paths;
- `/proc`, `/sys`, `/dev`, `/run`;
- Vim runtime/config/plugin files;
- Nano/Emacs runtime files where applicable;
- `.viminfo`;
- `.swp`, `.swo`, `.swx`;
- editor backup/temp files;
- deleted FDs;
- non-regular files;
- configured exclusions.

### Rust retry sequence

Do not make dynamic discovery part of initial Rust parity.

After parity:

1. implement in `bvi` only;
2. Linux only initially;
3. test ordinary `bvi a.txt` for zero regression;
4. add editor PID observation;
5. add `/proc/<pid>/fd` discovery;
6. aggressively filter runtime files;
7. dynamically baseline legitimate user files;
8. test `:e b.txt`, edit, `:w`;
9. verify `bedit -h b.txt` contains revision;
10. verify no Vim runtime files entered repo;
11. then generalise.

## Smoke Tests

The smoke suite is a behavioural contract.

At handover the known-good suite ends:

```text
[smoke] complete
```

It covers substantial existing behaviour including editing, history, get, diff, search, restore, tags/goto, ls variants, exclusions and error handling.

Codex should expand tests rather than weaken them.

Negative tests must explicitly expect non-zero exit codes where errors are the correct behaviour.

Keep tests deterministic. Separate timing/stress tests from core smoke tests where appropriate.

## Codex Working Rules

1. Read before changing.
2. Back up/commit before structural changes.
3. Keep Git clean and make coherent commits.
4. Run tests after each meaningful stage.
5. Never silently change CLI semantics during Rust migration.
6. Never weaken a previously passing test merely to get green; first understand the regression.
7. Prefer defensive preservation.
8. Preserve normal editor behaviour and argument pass-through.
9. Keep terminal output concise and phone-friendly.
10. Treat the Perl implementation and smoke suite as executable specification until Rust parity is complete.

## Immediate Codex Task

Start with **analysis and architecture**, not deletion.

Produce:

1. inventory of current files and roles;
2. current CLI command/flag matrix;
3. current repository/on-disk model;
4. editor-wrapper lifecycle;
5. save-watcher lifecycle;
6. smoke-test coverage matrix;
7. Rust crate/module proposal;
8. migration stages with explicit parity gates;
9. risks and ambiguous behaviours requiring maintainer decisions.

Then implement the first Rust parity slice.

Do not attempt dynamic FD discovery until the Rust baseline passes parity tests.

## Success Condition

The migration is successful when a user can replace the Perl implementation with Rust and continue using bedit without relearning it or losing any safety behaviour.

Only after that baseline is secure do we push toward the stronger objective:

> Open an editor through bedit, navigate to another real file from inside the editor, save it, and have bedit protect it automatically without plugins or changes to editing habits.
