# Installing Bedit

No Rust toolchain is needed for a prebuilt release. Extract the archive and run:

```sh
./install_bedit.sh
```

The interactive installer defaults to a named-command user installation under
`~/.local`; system/all-users installation defaults to transparent integration.
Transparent mode installs every supported blocking shim even when its editor is
absent, and resolves the real executable safely at invocation time. Use
`./install_bedit.sh --help` for unattended user/system,
named/transparent, sudo-history, PATH, upgrade, and uninstall options.

For a source checkout, build all release binaries and use the same installer:

```sh
cargo build --release
./install_bedit.sh --from-build target/release
```

The installer never deletes Bedit history. System installs use `/usr/local` and
never overwrite `/usr/bin`.
