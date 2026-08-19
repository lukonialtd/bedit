#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-security.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "[security][FAIL] $*" >&2; exit 1; }

cd "$ROOT"
cargo test --lib mutation::tests::concurrent_writers_publish_unique_complete_revisions -- --exact
cargo test --lib mutation::tests::mirror_root_symlink_fails_without_touching_victim -- --exact
cargo test --lib mutation::tests::ide_publication_metadata_rejects_symlinked_directory_without_touching_victim -- --exact
cargo test --lib mutation::tests::ide_restore_metadata_rejects_symlinked_directory_without_touching_victim -- --exact
cargo test --lib trusted_fs::tests -- --nocapture
cargo test --lib installer::tests -- --nocapture

cargo build >/dev/null
cargo build --release >/dev/null
grep -aF BEDIT_DISCOVERY_MARKER target/debug/bvi-rust >/dev/null ||
  fail 'debug build omitted the explicit discovery test hook'
if grep -aF BEDIT_DISCOVERY_MARKER target/release/bvi-rust >/dev/null; then
  fail 'release build contains the discovery marker hook'
fi
grep -aF BEDIT_PUBLICATION_MARKER target/debug/bvi-rust >/dev/null ||
  fail 'debug build omitted the explicit publication test hook'
if grep -aF BEDIT_PUBLICATION_MARKER target/release/bvi-rust >/dev/null; then
  fail 'release build contains the publication marker hook'
fi

mkdir -p "$TMP/victim" "$TMP/root"
printf 'sentinel\n' >"$TMP/victim/sentinel"
ln -s "$TMP/victim" "$TMP/root/prefix"
if BEDIT_RUST_BIN_DIR="$ROOT/target/debug" BEDIT_CONFIG_DIR="$TMP/config" \
  "$ROOT/install_bedit.sh" --non-interactive --scope user --prefix "$TMP/root/prefix" \
  >"$TMP/install.out" 2>"$TMP/install.err"; then
  fail 'installer accepted a symlink prefix'
fi
grep -F 'unsafe symlink in install path' "$TMP/install.err" >/dev/null ||
  fail 'installer symlink diagnostic missing'
[ "$(cat "$TMP/victim/sentinel")" = sentinel ] || fail 'installer modified redirected victim'
[ "$(find "$TMP/victim" -mindepth 1 -maxdepth 1 | wc -l)" -eq 1 ] ||
  fail 'installer wrote through redirected prefix'

grep -F 'secure_path' "$ROOT/README.txt" "$ROOT/INSTALL.md" >/dev/null ||
  fail 'sudo secure_path contract is not documented'
echo '[security][PASS] mirror, locking, release-hook, installer topology, and PATH contract'
