# Building Bedit

Bedit uses stable Rust 2021 and Cargo. Linux is the primary verified platform;
building requires ordinary native compilation tools plus the external `diff`
and `patch` utilities used by Bedit. macOS builds use the same Rust workflow,
but real macOS dynamic-editor discovery verification remains provisional and
requires `lsof` at runtime.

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

Development commands under `bin/` select `target/debug` and are not release
payloads. `target/release` is the source-build installation input. Normal users
should use a prebuilt release archive and need neither Rust nor Cargo.
