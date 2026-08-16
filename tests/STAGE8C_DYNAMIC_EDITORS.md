# Stage 8C Linux dynamic editor discovery

Stage 8C reuses the shared Stage 8B `/proc/<editor-pid>/fd` and bounded Linux
directory-event observers, candidate
filter, and existing save-watcher target collection. Wrapper profiles only select
whether discovery is enabled and add editor-specific asset roots/name rules.
There are no per-editor scan loops or additional PID sources.

Installed editor results:

- `bnano`: GNU Nano 7.2 supports a second named buffer in multibuffer mode. A
  real PTY session opens `b.txt` after `a.txt`, edits/saves it, and produces one
  interoperable revision from the pre-edit baseline.
- `bpico`: `/usr/bin/pico` resolves to GNU Nano 7.2 but Pico-compatibility mode's
  read-file operation inserts into the current buffer instead of opening a second
  named editing buffer. Dynamic second-target discovery is therefore not
  applicable on this host and is not artificially enabled.
- `bemacs`: GNU Emacs 29.3 uses its direct child PID. A real batch session calls
  `find-file` for `b.txt`, edits/saves it, and produces one interoperable revision.
- `bed`: GNU ed 1.20.1 supports `e b.txt`, but `strace` proves it opens and closes
  the second file synchronously before reading its next command. It exposes no
  stable second-file FD to a polling observer, so Stage 8C is not applicable.

Nano filtering adds system Nano syntax roots, `~/.config/nano`, `nanorc`, and
`.nanorc`. Emacs filtering adds system Emacs/site-lisp roots, `~/.emacs.d`,
`~/.config/emacs`, `~/.local/share/emacs`, init/config names, lock files,
autosaves, and backups. Normal user `.el` files outside those roots remain
eligible. All profiles retain the Stage 8B general, exclusion, repository,
special-file, standard-descriptor, deduplication, and temporary-file filters.

`tests/stage8c_dynamic_editors.sh` verifies real Nano and Emacs edit/save/exit
boundaries, exact pre-edit backups, one revision, Rust rendering, and
the Pico/ed applicability probes. Test-only marker environment variables let the
PTY/Emacs drivers wait until the requested path is baselined instead of relying
on sleeps. Every real-editor boundary has an external foreground-process timeout,
and Nano/Emacs also have internal deadlines, so readiness failure cannot strand
an editor or suite. Discovery remains best effort and Linux-only;
macOS/lsof, other process-tree discovery, TUI work, and repository-format changes
remain out of scope.
