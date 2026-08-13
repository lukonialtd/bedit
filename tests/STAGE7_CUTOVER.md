# Stage 7 cutover contract

Rust is the default implementation for `bedit`, `bed`, `bvi`, `bnano`, `bpico`,
and `bemacs`. The intact Perl references are explicitly available by appending
`-perl` to each command name.

`install_bedit.sh --prefix PREFIX --implementation rust` installs both
implementations and points the six normal commands at Rust. Roll back with
`--implementation perl --no-copy`; re-cut over with `--implementation rust
--no-copy`. These switches only replace command symlinks and never touch a Bedit
repository. There is deliberately no automatic fallback when Rust fails.

`tests/stage7_cutover.sh` proves repo-local routing, isolated installed routing,
executable symlink targets, idempotent update, rollback/re-cutover, repository
non-mutation, visible Rust failure, explicit Perl availability, and Stage 8 scope
guards. It also runs the Stage 4–6 parity matrices in full Rust-vs-Perl shadow
mode, covering representative read-only CLI, mutating CLI, wrappers, repository
interoperability, and the approved defensive-preservation divergence.

Stage 8A post-parity hardening and Stage 8B Linux-only bvi discovery are complete.
Discovery for other editors/platforms and any bare-`bedit` TUI remain deferred.
