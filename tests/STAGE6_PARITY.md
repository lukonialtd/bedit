# Stage 6 editor-wrapper parity matrix

`tests/stage6_parity.sh` first exercises each active Perl wrapper through a
deterministic fake editor, then applies the same contract to the Rust wrapper
binaries. The fake editor records argv byte-for-byte and simulates stable writes,
multiple writes, no writes, stdio, explicit exit codes, and termination.

| Area | Coverage |
| --- | --- |
| Shared launch | Wrapper→editor mapping, `BEDIT_EDITOR` override, unchanged argv, stdin/stdout/stderr, exit status |
| Targets | Existing/new, relative/absolute, multiple files, option values, `--`, directories, exclusions, repository internals |
| Watcher | Stable polling near 20 ms, repeated human-paced saves, final flush, no-edit backup, backup-only diff failure |
| Editors | Fake-editor parity for bed/ed, bvi/vi, bnano/nano, bpico/pico, bemacs/emacs; real non-interactive ed, vi, Nano/Pico version, and Emacs batch edit checks |
| Process | Signal-derived exit, final safe flush, no surviving editor/watcher process |
| UI | TTY-only startup splash and exit banner, injected zero delay, banner ordering, no ANSI or delay when redirected |
| Interop | Perl reads and renders Rust-wrapper legacy revisions; Rust continues rendering them |

Dynamic files opened after editor startup are deliberately absent from this matrix
and remain deferred. Very rapid writes may coalesce; deterministic repeated-save
tests use human-scale separation relative to the injected poll interval.
