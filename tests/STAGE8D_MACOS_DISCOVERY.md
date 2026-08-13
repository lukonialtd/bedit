# Stage 8D macOS discovery verification handoff

Stage 8D introduces a single `OpenFileDiscovery` seam. Linux retains its
`/proc/<pid>/fd` backend unchanged; macOS selects a bounded `lsof -Fn -p PID`
backend. Both return paths to the existing shared candidate filter and save
watcher. There is no second filter or watcher implementation.

The lsof parser consumes machine fields rather than display columns. It accepts
only absolute `n` records associated with numeric descriptors above 2, preserves
spaces and Unicode bytes, ignores malformed/partial records and descriptor roles
such as `cwd`/`txt`, and deduplicates paths. `lsof` is spawned directly without a
shell in its own process group. A two-second backend deadline kills and reaps the
whole group; missing commands, nonzero exits, and timeouts return an error that
the editor session deliberately ignores, preserving explicit-file tracking and
avoiding warning spam.

macOS discovery defaults to 300 ms, separately from the save poll, and remains
configurable through `BEDIT_DISCOVERY_SECS`. macOS roots add MacVim/Vim and
Emacs/Aquamacs application bundles, Homebrew Nano data, and system Emacs support
data. `/System/Library`, `/usr/lib`, `/private/var/run`, and the `T` subtree of
macOS per-user temporary folders are rejected. `/Users`, `/Volumes`, `/Library`
generally, and `/private` generally are not blanket-rejected. Shared Vim, Nano,
Emacs, repository, exclusion, regular-file, deleted, temporary, and duplicate
filters remain authoritative; ordinary user `.el` files stay eligible.

Deterministic Linux-host tests cover parser records, spaces, Unicode,
deduplication, malformed output, exact direct argv, missing lsof, command failure,
bounded timeout/process-group cleanup, cadence, user-file acceptance, and macOS
system/temp rejection. The macOS backend selection test is platform-gated.

This Linux host cannot complete Stage 8D. On a Mac with Rust, Perl, lsof, Vim,
GNU Emacs, and Python 3 (plus `pexpect` when Nano is installed), run:

```sh
cargo fmt -- --check
cargo check --all-targets
cargo test --all-targets
cargo clippy --all-targets --all-features -- -D warnings
tests/stage8d_macos_discovery.sh
```

The script has finite process-group deadlines and must prove real bvi and bemacs
second-file saves, Rust/Perl rendering, exact revision counts, clean repository
contents, clean exits, and no surviving editor/lsof processes. It also exercises
Nano when installed. Pico compatibility mode and ed remain not applicable unless
the installed implementation exposes a persistent second named-file descriptor.

After those real boundaries pass, run all Stage 4–8C Linux/parity gates on the
appropriate hosts, inspect the diff, and only then create the Stage 8D milestone
commit. No Stage 8D completion claim or commit is authorized from Linux-only
evidence.
