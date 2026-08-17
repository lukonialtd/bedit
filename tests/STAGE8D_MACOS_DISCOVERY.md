# Stage 8D macOS discovery verification

Current platform status: the discovery adapter remains implemented, but its
history-producing journeys are not a supported release boundary while the
trusted-FD repository mutation backend is Linux-only. The historical evidence
below characterizes discovery mechanics; current macOS CI instead validates
library-level read-only presentation, metadata commands, and explicit
mutation/installation failure. It must not
be cited as current editing/history or privileged-support evidence.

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
data. `/System/Library`, `/usr/lib`, `/private/var/run`, and immediate editor
temporary assets in macOS per-user temporary folders are rejected. Nested
ordinary project files remain eligible. `/Users`, `/Volumes`, `/Library`
generally, and `/private` generally are not blanket-rejected. Shared Vim, Nano,
Emacs, repository, exclusion, regular-file, deleted, temporary, and duplicate
filters remain authoritative; ordinary user `.el` files stay eligible.

Deterministic Linux-host tests cover parser records, spaces, Unicode,
deduplication, malformed output, exact direct argv, missing lsof, command failure,
bounded timeout/process-group cleanup, cadence, user-file acceptance, and macOS
system/temp rejection. The macOS backend selection test is platform-gated.

Stage 8D received real macOS ARM64 verification on GitHub-hosted `macos-15` in
CI run `31885163618` (2026-08-15). The job executed the actual bounded `lsof`
backend and passed same-session second-file discovery for real Vim and GNU
Emacs, plus Nano because it was installed. Each boundary verified one expected
revision, rendered content, no unrelated repository entries, successful editor
exit, and no surviving editor or `lsof` process. The same job passed Rust tests,
clippy, and native archive installability. Pico compatibility mode and ed remain
not applicable because their installed/capability model does not expose a stable
same-session second-file boundary.

To repeat the accepted boundary on a Mac with Rust, lsof, Vim, GNU Emacs, and
Python 3 (plus `pexpect` when Nano is installed), run:

```sh
cargo fmt -- --check
cargo check --all-targets
cargo test --all-targets
cargo clippy --all-targets --all-features -- -D warnings
tests/stage8d_macos_discovery.sh
```

The script has finite process-group deadlines and must prove real bvi and bemacs
second-file saves, Rust rendering, exact revision counts, clean repository
contents, clean exits, and no surviving editor/lsof processes. It also exercises
Nano when installed. Pico compatibility mode and ed remain not applicable unless
the installed implementation exposes a persistent second named-file descriptor.

Linux Stage 4–8C regression gates passed in the same hosted CI run. This closes
the provisional real-Mac verification gap for the implemented Stage 8D scope;
it does not claim Intel-macOS runtime execution or broader macOS support beyond
the tested backend/editor set.
