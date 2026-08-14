# Releasing Bedit

No release is published automatically by the repository today.

1. Update `version` in `Cargo.toml`, refresh `Cargo.lock`, and confirm
   `bedit --version` reports the intended value.
2. Run formatting, check, all-target tests, Clippy with warnings denied, every
   current Stage suite, conformance, smoke, installer/package tests, and real
   editor/temp-prefix boundaries.
3. Produce the seven release binaries for each target. Cross compilation and
   signing/notarization are release-operator responsibilities; do not describe a
   cross-built macOS archive as editor-boundary verified.
4. For each binary directory, run:

```sh
scripts/package_release.py --target linux-x86_64  --binary-dir TARGET_DIR --output dist
scripts/package_release.py --target linux-aarch64 --binary-dir TARGET_DIR --output dist
scripts/package_release.py --target macos-arm64    --binary-dir TARGET_DIR --output dist
scripts/package_release.py --target macos-x86_64  --binary-dir TARGET_DIR --output dist
```

The deterministic packager writes:

- `bedit-linux-x86_64.tar.gz`
- `bedit-linux-aarch64.tar.gz`
- `bedit-macos-arm64.tar.gz`
- `bedit-macos-x86_64.tar.gz`
- `SHA256SUMS`

Each archive contains the complete binary payload, production installer,
README/install notes, manual pages, and license. Verify checksums, extract every
archive, run `bedit --version`, perform isolated install/uninstall sanity checks,
and execute real platform/editor boundaries before uploading artifacts to a
GitHub Release.

`cargo-dist` was evaluated but not adopted for this milestone. It can package
multiple binaries and generate checksums, but Bedit must ship its existing
source/release-shared installer with machine sudo policy, transparent editor
resolution, reversible mode changes, and history-preserving uninstall semantics.
The small packager keeps that product contract visible without adding generated
publishing automation. Revisit cargo-dist for hosted cross-platform builds,
signing, and GitHub publication after those workflows are approved.
