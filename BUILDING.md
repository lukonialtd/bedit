# Building Bedit

Bedit uses Rust 2021 and Cargo. CI pins Rust `1.88.0`; changes must remain green
on that toolchain rather than relying on an older distro compiler. Linux and
normal-user macOS behavior are verified platforms. Building requires ordinary
native compilation tools plus the external `diff` and `patch` utilities used by
Bedit. macOS builds use the same workflow and require `lsof` for dynamic
discovery.

Build and verify a release candidate:

```sh
cargo build --release
cargo test --all-targets
cargo clippy --all-targets --all-features -- -D warnings
```

Install that exact build with the production installer:

```sh
./install_bedit.sh --from-build target/release
```

The default is a user/named installation under `~/.local`; see
`./install_bedit.sh --help` for system, transparent, sudo-history, and unattended
options. The installer validates the complete release build before changing an
existing installation.

Uninstall without deleting history or machine policy:

```sh
./install_bedit.sh --scope user --uninstall --non-interactive
```

The release build also produces `bedit-ide`, installed beside the named Bedit
commands. Development commands under `bin/` select `target/debug` and are not release
payloads. `target/release` is the source-build installation input. Normal users
should use a prebuilt release archive and need neither Rust nor Cargo.

## CI and release candidates

Pull requests and `main` run a fast Rust quality job, Linux release/editor gates,
a RustSec audit, and a real macOS ARM64 discovery job. Release builds use native
GitHub-hosted runners:

| Rust target | Runner | Artifact |
| --- | --- | --- |
| `x86_64-unknown-linux-gnu` | `ubuntu-24.04` | `bedit-linux-x86_64.tar.gz` |
| `aarch64-unknown-linux-gnu` | `ubuntu-24.04-arm` | `bedit-linux-aarch64.tar.gz` |
| `x86_64-apple-darwin` | `macos-15-intel` | `bedit-macos-x86_64.tar.gz` |
| `aarch64-apple-darwin` | `macos-15` | `bedit-macos-arm64.tar.gz` |

The release-candidate workflow is manually dispatched and cannot publish. Its
downloaded bundle can be verified locally with:

```sh
scripts/release_metadata.py verify-dist --dist dist
(cd dist && sha256sum -c SHA256SUMS)
```

Fast mandatory checks are formatting, check, tests, and Clippy. Release gates
add all Stage/TUI/editor-session/installer/package/conformance/smoke boundaries.
Real editor and macOS discovery tests are environment-specific, bounded gates;
they are not replaced by compilation alone.
