# Bedit — Dynamic File Discovery Inside Editor Sessions

## Objective

Extend the existing `bvi` / editor-wrapper save watcher so that bedit can protect files which were **not passed on the original command line**, but are opened later from inside the running editor.

Example:

```bash
bvi a.txt
```

Then, from inside Vim:

```vim
:e b.txt
```

If `b.txt` is edited and saved, bedit should discover it, establish a baseline, and begin recording its saves just as though it had originally been launched with:

```bash
bvi a.txt b.txt
```

The aim is that a user should find it very difficult to edit a file through a bedit editor wrapper without that file being protected.

## Existing Save-Watcher Model

The wrappers already watch files explicitly supplied to the editor.

For each tracked file they:

1. Take a baseline copy before editing.
2. Run the real editor.
3. Poll the filesystem while the editor remains open.
4. Detect saves.
5. Store a backup and diff as a new revision.
6. Update the baseline after each committed save.
7. Perform a final flush when the editor exits.

This allows multiple `:w` operations during one Vim session to create multiple bedit revisions.

## Proposed Dynamic Discovery

The proposed extension was to inspect the files opened by the editor process while it is running.

### Linux

Primary implementation:

```text
/proc/<editor-pid>/fd/*
```

Resolve the file-descriptor symlinks periodically and look for regular files that are not already being watched.

Linux is the primary target because bedit is expected to be particularly useful on servers, VPSs, cloud machines and other Unix-like environments.

### macOS

Possible fallback:

```bash
lsof -p <editor-pid>
```

### Windows

No dynamic discovery was considered necessary initially.

The normal explicitly supplied file watching would continue to work.

## Required Process Architecture

The wrappers historically launched the editor using:

```perl
system($editor, @editor_args);
```

That blocks the wrapper and does not conveniently expose the running editor PID.

Dynamic discovery therefore requires explicit process creation:

```text
wrapper
   |
   +-- fork editor
   |      |
   |      +-- exec real editor
   |
   +-- fork watcher
          |
          +-- knows editor PID
          +-- polls explicitly tracked files
          +-- inspects editor file descriptors
          +-- dynamically adds discovered files
```

The parent waits for the editor. When the editor exits, it signals the watcher to perform its final flush and terminate.

The separate watcher remains necessary because save polling must continue while the parent is waiting for the interactive editor.

## Discovery Behaviour

On each watcher poll:

1. Check already tracked files for saves.
2. Inspect the editor's currently open file descriptors.
3. Resolve candidate paths.
4. Reject irrelevant files.
5. For each newly discovered legitimate file:
   - record its current state as the baseline;
   - add it to the tracked-file set;
   - begin normal save detection.

From that point onward, a discovered file should behave exactly like an explicitly supplied file.

## Files That Must Be Ignored

The first implementation exposed an important problem: Vim itself opens many files.

Examples accidentally captured included:

```text
vimrc
syntax.vim
synload.vim
syncolor.vim
filetype.vim
netrwPlugin.vim
```

Dynamic discovery therefore needs a strong filtering layer.

At minimum ignore:

- bedit's own repository files;
- `/proc`, `/sys`, `/dev`, `/run`;
- Vim runtime/configuration/plugin files;
- Nano/Emacs runtime files where applicable;
- Vim swap files (`.swp`, `.swo`, `.swx`);
- editor backup/temp files;
- `.viminfo`;
- deleted file descriptors;
- non-regular files;
- anything matching the user's bedit exclusion rules.

The filtering should be conservative: an uncertain candidate should not automatically become a bedit revision.

## Defensive Revision Policy

The desired bedit philosophy is:

> Preserve something rather than silently preserve nothing.

Normal successful save:

```text
backup + diff
```

If diff generation fails:

```text
backup only
```

and report something similar to:

```text
bedit: warning: diff failed for b.txt; saved backup-only revision 17
```

If a dynamically discovered file is found too late to reconstruct its previous state reliably, preserve the current state as a backup-only revision and clearly indicate that the safety mechanism degraded.

No changed file should silently disappear because a secondary operation failed.

## Final Flush

The final flush is critical.

Even if polling misses a save boundary, when the editor exits the watcher should compare every tracked file against its latest baseline.

This guarantees that the final state can still be captured even when intermediate saves were too close together for polling to observe independently.

Multiple very rapid scripted saves may legitimately collapse into fewer revisions. Human saves are expected to be far enough apart that normal polling catches them.

## Why the First Attempt Was Rolled Back

The initial FD-discovery implementation was rolled back because it destabilised otherwise working editor wrappers.

Observed problems included:

```text
"my" variable $editor_pid masks earlier declaration in same scope
```

and unwanted revisions such as:

```text
bedit: accessed but didn't edit vimrc
bedit: accessed but didn't edit syntax.vim
bedit: accessed but didn't edit synload.vim
bedit: accessed but didn't edit syncolor.vim
```

During rollback it also became clear that some wrapper backups represented different historical stages of the save-watcher implementation.

The system was restored to a known-good baseline where:

- `bvi` works;
- `bed` works;
- explicit files are backed up and diffed;
- smoke tests pass;
- Vim runtime files are not captured.

Dynamic FD discovery should therefore be reintroduced as a deliberately isolated feature rather than patched broadly across the wrappers.

## Recommended Next Implementation

Implement and test the feature first in `bvi` only.

Suggested sequence:

1. Preserve the current known-good `bvi`.
2. Replace only the editor-spawn mechanism with explicit `fork` / `exec`.
3. Verify ordinary `bvi a.txt` remains identical in behaviour.
4. Give the watcher the editor PID.
5. Add Linux `/proc/<pid>/fd` discovery.
6. Add conservative candidate filtering.
7. Test `bvi a.txt`, then inside Vim `:e b.txt`.
8. Save `b.txt` and verify a normal bedit revision appears.
9. Verify Vim runtime/config files never appear in the repository.
10. Test multiple buffers and splits.
11. Test final-flush behaviour.
12. Only after `bvi` is solid, generalise the mechanism to the other wrappers.

## Acceptance Test

A successful end-to-end test should look conceptually like:

```bash
printf 'AAA\n' > a.txt
printf 'BBB\n' > b.txt

bvi a.txt
```

Inside Vim:

```vim
:e b.txt
```

Edit `b.txt`, then:

```vim
:w
:q
```

After exiting:

```bash
bedit -h b.txt
```

must show a revision created by the Vim session even though `b.txt` was never supplied to `bvi` on the command line.

At the same time:

```bash
bedit -ls '*'
```

must not contain Vim runtime/configuration files merely because Vim opened them.

## Long-Term Goal

The intended user experience is:

> If you edit a real user file through a bedit editor wrapper, bedit protects it automatically — including files you navigate to after the editor has already started.

Explicit command-line files remain guaranteed tracking.

Dynamic editor-process discovery adds protection for files opened later inside the editor, without requiring Vim plugins, editor-specific hooks, or changes to the user's editing habits.
