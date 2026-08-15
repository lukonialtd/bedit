# Releasing Bedit

Ordinary pushes and pull requests never publish releases. A release is created
only by pushing an explicit `vX.Y.Z` tag whose version exactly matches
`Cargo.toml`. Do not create that tag until all review steps below are complete.

1. Require the `main` branch CI workflow to be green.
2. Update `version` in `Cargo.toml`, refresh `Cargo.lock`, and confirm
   `bedit --version` reports the intended value.
3. Run the local Rust, Stage, TUI, editor, installer, packaging, conformance, and
   smoke gates. Validate release metadata with:

```sh
scripts/release_metadata.py check-tag --tag v0.1.0
tests/ci_release_engineering.sh
```

4. Run **Release candidate dry run** from GitHub Actions. This read-only
   `workflow_dispatch` builds and natively tests all four targets, then uploads a
   `bedit-release-bundle` workflow artifact. It has no release permission or
   publication step.
5. Download the bundle, verify it, and install each artifact on its matching
   platform:

```sh
scripts/release_metadata.py verify-dist --dist dist
(cd dist && sha256sum -c SHA256SUMS)
scripts/verify_release_archive.sh dist/bedit-linux-x86_64.tar.gz
```

6. Review the macOS jobs separately. The hosted ARM64 job runs the actual `lsof`
   discovery backend plus bounded real Vim, Emacs, and applicable Nano editor
   boundaries. Stage 8D's real-Mac gap was closed by the successful, reviewed
   ARM64 hosted boundary in CI run `31885163618`; future releases must keep this
   job green. Intel artifacts are built and install-tested natively, but this
   statement does not imply separate Intel editor-discovery runtime coverage.
7. Create and push the reviewed version tag. The **Publish tagged release**
   workflow revalidates the version, reruns full gates, builds all targets,
   verifies the complete artifact set and checksums, creates GitHub/Sigstore
   provenance attestations, and only then creates the GitHub Release.
8. Verify `SHA256SUMS` and provenance with GitHub CLI:

```sh
gh attestation verify dist/bedit-linux-x86_64.tar.gz --repo OWNER/REPOSITORY
```

No private signing key is stored or required. The release workflow needs GitHub
Actions enabled plus its declared `contents: write`, `id-token: write`, and
`attestations: write` job permissions. If organization policy blocks OIDC or
attestations, an administrator must allow them before tagging; do not bypass the
failed provenance step.
9. Smoke-install one downloaded published archive into an isolated prefix and
   confirm uninstall preserves history before announcing the release.

For a fully local packaging rehearsal, produce the seven release binaries for
each target and run:

```sh
scripts/package_release.py --target linux-x86_64  --binary-dir TARGET_DIR --output dist
scripts/package_release.py --target linux-aarch64 --binary-dir TARGET_DIR --output dist
scripts/package_release.py --target macos-arm64    --binary-dir TARGET_DIR --output dist
scripts/package_release.py --target macos-x86_64  --binary-dir TARGET_DIR --output dist
scripts/release_metadata.py checksums --dist dist
scripts/release_metadata.py verify-dist --dist dist
```

The deterministic packager and metadata validator write:

- `bedit-linux-x86_64.tar.gz`
- `bedit-linux-aarch64.tar.gz`
- `bedit-macos-arm64.tar.gz`
- `bedit-macos-x86_64.tar.gz`
- `SHA256SUMS`

Each archive contains the complete binary payload, production installer,
README/install notes, manual pages, and license. The workflows call this same
packager; archive layout is not duplicated in YAML.

`cargo-dist` was evaluated but not adopted. Bedit must ship its existing shared
installer with machine sudo policy, transparent editor resolution, reversible
mode changes, and history-preserving uninstall semantics. The small packager
keeps that contract visible while GitHub Actions owns native orchestration,
provenance, and publication.

GitHub artifact attestations were selected instead of a separate cosign/checksum
signature because they provide identity-backed keyless Sigstore provenance with
no repository secret. A separate SBOM is deferred: adding and pinning a second
Rust packaging tool is not justified for the current small dependency graph.
Reconsider SPDX or CycloneDX output when a consumer or distribution channel has
a concrete SBOM requirement.
