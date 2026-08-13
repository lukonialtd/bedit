# Stage 8A hardening contract

Stage 8A preserves the Rust command surface and legacy repository format. The
Stage 8E Rust-only product retains these hardening checks. Stage 8A added no TUI,
or dynamic discovery.

`tests/stage8a_hardening.sh` covers four concrete regressions:

- an incomplete installed implementation cannot partially switch default links;
- a vanished current directory produces an ordinary CLI error, not a panic;
- a repository error in the save watcher terminates and reaps the editor child;
- failure to publish a restore/goto revision rolls the live file back to its
  prior bytes.

The production panic/error review found no other ordinary-input panic hazards.
The remaining `unwrap` calls are test code or path invariants. Unix `unsafe` is
limited to terminal state, signal forwarding, and process checks around wrapper
lifecycle. Terminal state now also restores during error unwinding. Existing
final-flush, stable-write, delete/recreate, same-size-write, signal, exit-status,
and backup-only coverage remains in the Stage 5 and Stage 6 suites.

Known limitations are deliberately unchanged: an editor killed by a signal keeps
the accepted legacy wrapper status mapping; broader job-control/SIGTSTP behavior
has only the existing deterministic boundary; publication uses same-directory
atomic rename but does not claim a cross-file transaction or durable `fsync`;
and shell suites use GNU `timeout` plus GNU `date -d` in legacy timestamp
rendering, both real macOS portability concerns. Linux is tested;
macOS parity is not claimed. Installer source-copy partial-failure rollback and
broader cross-platform expansion remain deferred rather than changing semantics
without a concrete supported transaction model.
