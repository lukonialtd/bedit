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
scripts/release_metadata.py check-tag --tag v0.1.1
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
   and verifies the complete artifact set and checksums. For supported
   repositories it then creates GitHub/Sigstore provenance attestations before
   creating the GitHub Release.
8. Verify `SHA256SUMS` and, when present, provenance with GitHub CLI:

```sh
gh attestation verify dist/bedit-linux-x86_64.tar.gz --repo OWNER/REPOSITORY
```

No private signing key is stored or required. The release workflow needs GitHub
Actions enabled plus its declared `contents: write`, `id-token: write`, and
`attestations: write` job permissions.

## Temporary private-repository attestation exception

Bedit remains a user-owned private repository. It is licensed under the GNU
General Public License v3.0 or later (`GPL-3.0-or-later`). GitHub does not
persist artifact attestations for user-owned private
repositories on the current account plan. A release from exactly that repository
class therefore records a visible workflow warning and release-note disclosure,
then may publish without an attestation after every normal release gate and
`SHA256SUMS` verification succeeds.

This exception is not equivalent to attested provenance. `SHA256SUMS` is the
authoritative integrity metadata for such a release and remains release-blocking.
The keyless `actions/attest-build-provenance@v3` path remains configured for all
other repository classes. It becomes mandatory automatically if the repository
is public or otherwise leaves the narrow user-owned private-repository class;
any failure on that supported path blocks publication. Other OIDC, permission,
policy, action, or persistence failures must not use this exception.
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
