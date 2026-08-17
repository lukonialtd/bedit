#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-ci-release.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "[ci-release][FAIL] $*" >&2; exit 1; }

METADATA="$ROOT/scripts/release_metadata.py"
[ -x "$METADATA" ] || fail 'release metadata validator is missing'
ARCHIVE_VERIFIER="$ROOT/scripts/verify_release_archive.sh"
grep -F "b'BEDIT'" "$ARCHIVE_VERIFIER" >/dev/null ||
  fail 'release archive verifier does not require the uppercase TUI marker'
! grep -F "b'Bedit'" "$ARCHIVE_VERIFIER" >/dev/null ||
  fail 'release archive verifier still accepts the stale mixed-case TUI marker'
grep -F "ansi.sub(b'', seen)" "$ARCHIVE_VERIFIER" >/dev/null ||
  fail 'release archive verifier does not inspect rendered terminal text'

# Tag validation is exact and derived from Cargo.toml, not duplicated metadata.
"$METADATA" check-tag --tag v0.1.0 >/dev/null
if "$METADATA" check-tag --tag v0.1.1 >"$TMP/tag.out" 2>"$TMP/tag.err"; then
  fail 'mismatched tag was accepted'
fi
grep -F 'does not match Cargo.toml version 0.1.0' "$TMP/tag.err" >/dev/null ||
  fail 'mismatched tag diagnostic is unclear'
if "$METADATA" check-tag --tag 0.1.0 >/dev/null 2>&1; then
  fail 'tag without v prefix was accepted'
fi

# The target matrix and artifact names are one testable source of truth.
"$METADATA" matrix >"$TMP/matrix.json"
python3 - "$TMP/matrix.json" <<'PY'
import json, sys
rows = json.load(open(sys.argv[1], encoding='utf-8'))['include']
expected = {
 ('x86_64-unknown-linux-gnu', 'ubuntu-24.04', 'linux-x86_64', 'bedit-linux-x86_64.tar.gz'),
 ('aarch64-unknown-linux-gnu', 'ubuntu-24.04-arm', 'linux-aarch64', 'bedit-linux-aarch64.tar.gz'),
 ('x86_64-apple-darwin', 'macos-15-intel', 'macos-x86_64', 'bedit-macos-x86_64.tar.gz'),
 ('aarch64-apple-darwin', 'macos-15', 'macos-arm64', 'bedit-macos-arm64.tar.gz'),
}
actual = {(r['target'], r['runner'], r['package_target'], r['artifact']) for r in rows}
if actual != expected:
    raise SystemExit(f'target matrix mismatch: {actual!r}')
if not all(r.get('native') is True for r in rows):
    raise SystemExit('release matrix must use native runners')
PY

# Completeness/checksum verification fails closed before publication.
mkdir "$TMP/dist"
for artifact in bedit-linux-x86_64.tar.gz bedit-linux-aarch64.tar.gz \
  bedit-macos-x86_64.tar.gz bedit-macos-arm64.tar.gz; do
  printf '%s\n' "$artifact" >"$TMP/dist/$artifact"
done
"$METADATA" checksums --dist "$TMP/dist"
"$METADATA" verify-dist --dist "$TMP/dist"
printf 'corrupt\n' >>"$TMP/dist/bedit-linux-x86_64.tar.gz"
if "$METADATA" verify-dist --dist "$TMP/dist" >/dev/null 2>"$TMP/corrupt.err"; then
  fail 'corrupt artifact checksum was accepted'
fi
grep -F 'checksum mismatch' "$TMP/corrupt.err" >/dev/null || fail 'checksum diagnostic is unclear'
"$METADATA" checksums --dist "$TMP/dist"
rm "$TMP/dist/bedit-macos-arm64.tar.gz"
if "$METADATA" verify-dist --dist "$TMP/dist" >/dev/null 2>"$TMP/missing.err"; then
  fail 'missing required artifact was accepted'
fi
grep -F 'missing required release artifact' "$TMP/missing.err" >/dev/null ||
  fail 'missing artifact diagnostic is unclear'

CI="$ROOT/.github/workflows/ci.yml"
BUILD="$ROOT/.github/workflows/release-build.yml"
RC="$ROOT/.github/workflows/release-candidate.yml"
RELEASE="$ROOT/.github/workflows/release.yml"
for file in "$CI" "$BUILD" "$RC" "$RELEASE"; do [ -f "$file" ] || fail "missing workflow $file"; done

# Ordinary CI and dry-runs are read-only and cannot publish.
grep -F 'pull_request:' "$CI" >/dev/null || fail 'PR CI trigger missing'
grep -F 'branches: [main]' "$CI" >/dev/null || fail 'main CI trigger missing'
grep -F 'contents: read' "$CI" >/dev/null || fail 'CI read-only permission missing'
! grep -E 'contents: write|gh release|softprops/action-gh-release' "$CI" >/dev/null || fail 'CI can publish'
for workflow in "$CI" "$BUILD"; do
  grep -F 'ripgrep' "$workflow" >/dev/null || fail "Linux gates do not install rg: $workflow"
done
grep -F 'cargo build --locked --release --bins' "$CI" >/dev/null ||
  fail 'Linux CI does not build payload required by temp-prefix release boundary'
grep -F 'tests/real_editor_acceptance.sh' "$CI" >/dev/null || fail 'CI omits real-editor acceptance'
grep -F 'tests/real_editor_acceptance.sh' "$BUILD" >/dev/null || fail 'release build omits real-editor acceptance'
grep -F 'workflow_dispatch:' "$RC" >/dev/null || fail 'release-candidate dispatch trigger missing'
grep -F 'contents: read' "$RC" >/dev/null || fail 'release-candidate is not read-only'
! grep -E 'contents: write|gh release|softprops/action-gh-release|create-release' "$RC" >/dev/null ||
  fail 'release-candidate can publish'
! grep -E 'contents: write|gh release|softprops/action-gh-release|create-release' "$BUILD" >/dev/null ||
  fail 'reusable release build can publish'

# Only an explicit version tag workflow receives publication permissions.
grep -F "tags: ['v*.*.*']" "$RELEASE" >/dev/null || fail 'version-tag trigger missing'
grep -F 'contents: write' "$RELEASE" >/dev/null || fail 'release contents permission missing'
grep -F 'id-token: write' "$RELEASE" >/dev/null || fail 'release attestation permission missing'
grep -F 'attestations: write' "$RELEASE" >/dev/null || fail 'release attestation storage permission missing'
grep -F 'check-tag' "$RELEASE" >/dev/null || fail 'release does not validate tag/version'
grep -F 'verify-dist' "$RELEASE" >/dev/null || fail 'release does not fail closed on artifacts'
grep -F 'gh release create' "$RELEASE" >/dev/null || fail 'explicit release publication step missing'

# Publication is gated by keyless GitHub/Sigstore SLSA build provenance for
# exactly the files uploaded to the release. The generic actions/attest action
# requires a caller-supplied predicate and must not be used as a provenance
# shortcut.
python3 - "$RELEASE" <<'PY'
from pathlib import Path
import sys

workflow = Path(sys.argv[1]).read_text(encoding='utf-8')
approved_action = 'uses: actions/attest-build-provenance@v3'
if approved_action not in workflow:
    raise SystemExit('approved v3 build-provenance action missing')
if 'uses: actions/attest@' in workflow:
    raise SystemExit('generic attestation action cannot supply build provenance by itself')

expected_subjects = {
    'dist/bedit-linux-x86_64.tar.gz',
    'dist/bedit-linux-aarch64.tar.gz',
    'dist/bedit-macos-x86_64.tar.gz',
    'dist/bedit-macos-arm64.tar.gz',
    'dist/SHA256SUMS',
}
attest_start = workflow.index(approved_action)
publish_start = workflow.index('gh release create')
if attest_start >= publish_start:
    raise SystemExit('release publication is not gated by successful provenance')
attest_step_start = workflow.rindex('- name:', 0, attest_start)
attest_step_block = workflow[attest_step_start:publish_start]
attest_block = workflow[attest_start:publish_start]
actual_subjects = {
    line.strip()
    for line in attest_block.splitlines()
    if line.strip().startswith('dist/')
}
if actual_subjects != expected_subjects:
    raise SystemExit(
        f'provenance subject mismatch: expected {sorted(expected_subjects)!r}, '
        f'got {sorted(actual_subjects)!r}'
    )
if 'subject-path:' not in attest_block:
    raise SystemExit('build provenance must select release subjects by exact path')
if '${{ secrets.' in attest_block or 'private-key' in attest_block:
    raise SystemExit('release provenance must remain keyless and secret-free')

supported_condition = (
    "if: ${{ github.event.repository.visibility != 'private' || "
    "github.event.repository.owner.type != 'User' }}"
)
exception_condition = (
    "if: ${{ github.event.repository.visibility == 'private' && "
    "github.event.repository.owner.type == 'User' }}"
)
if supported_condition not in attest_step_block:
    raise SystemExit('attestation is not mandatory for every supported repository')
if exception_condition not in workflow:
    raise SystemExit('private user-owned repository exception is not explicit and narrow')
if 'continue-on-error' in attest_step_block:
    raise SystemExit('provenance failures must not be ignored')

exception_start = workflow.index(exception_condition)
exception_block = workflow[exception_start:publish_start]
required_notice = (
    'GitHub artifact attestation is unavailable for this user-owned private repository'
)
if required_notice not in exception_block:
    raise SystemExit('private-repository release warning is missing')
if 'bedit-attestation-policy-note.md' not in exception_block:
    raise SystemExit('private-repository release metadata notice is missing')

checksum_start = workflow.index('(cd dist && sha256sum -c SHA256SUMS)')
if checksum_start >= attest_start or checksum_start >= exception_start:
    raise SystemExit('checksum verification does not gate both provenance policies')
if workflow.index('needs: full-release-gates') >= publish_start:
    raise SystemExit('publication does not wait for all release gates')
PY

# Workflows call repository scripts instead of duplicating package/checksum layout.
grep -F 'scripts/package_release.py' "$BUILD" >/dev/null || fail 'shared packager not reused'
grep -F 'scripts/release_metadata.py matrix' "$BUILD" >/dev/null || fail 'shared matrix not reused'
grep -F 'scripts/verify_release_archive.sh' "$BUILD" >/dev/null || fail 'archive installability not tested'
grep -F 'scripts/release_metadata.py checksums' "$BUILD" >/dev/null || fail 'checksum generator not reused'
grep -F 'scripts/release_metadata.py verify-dist' "$BUILD" >/dev/null || fail 'artifact completeness not checked'

# No package-manager relaxation is permitted in release workflows.
for workflow in "$CI" "$BUILD"; do
  ! grep -F 'pip install --user' "$workflow" >/dev/null ||
    fail "macOS workflow uses PEP 668-incompatible user package installation: $workflow"
  ! grep -F 'HOMEBREW_NO_REQUIRE_TAP_TRUST' "$workflow" >/dev/null ||
    fail "macOS workflow disables Homebrew trust checks: $workflow"
done

# macOS is a truthful native-build/metadata target until its trusted-FD
# mutation backend reaches Linux-equivalent security. CI must exercise supported
# presentation surfaces and explicitly prove mutation/installation fail closed.
grep -F 'macOS ARM64 native metadata and mutation fail-closed' "$CI" >/dev/null ||
  fail 'macOS CI job does not state the supported platform boundary'
grep -F 'tests/macos_platform_policy.sh' "$CI" >/dev/null ||
  fail 'macOS CI omits the platform-policy runtime gate'
grep -F 'tests/macos_platform_policy.sh' "$BUILD" >/dev/null ||
  fail 'release build omits the macOS platform-policy gate'
grep -F 'scripts/verify_macos_release_archive.sh' "$CI" >/dev/null ||
  fail 'macOS CI uses the Linux install verifier'
grep -F 'scripts/verify_macos_release_archive.sh' "$BUILD" >/dev/null ||
  fail 'macOS release artifacts use the Linux install verifier'

echo '[ci-release] metadata and workflow contract complete'
