#!/bin/sh
set -eu

[ "$(uname -s)" = Darwin ] || { echo '[macos-policy][SKIP] macOS host required'; exit 77; }
fail() { echo "[macos-policy][FAIL] $*" >&2; exit 1; }
TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-macos-policy.XXXXXX")
trap 'chmod -R u+w "$TMP" 2>/dev/null || true; rm -rf "$TMP"' EXIT HUP INT TERM

cargo test --locked --test macos_read_only
cargo test --locked --lib trusted_fs::tests::unsupported_operations_fail_closed -- --exact
cargo test --locked --lib editor::tests
cargo test --locked --lib identity::tests
cargo test --locked --lib paths::tests
cargo build --locked --bins
[ "$(target/debug/bedit-rust --version)" = 'bedit 0.1.0' ] || fail 'version boundary'
target/debug/bedit-rust --editor-registry | grep -Fx 'vi bvi' >/dev/null || fail 'editor registry'
if target/debug/bedit-rust --trusted-install-helper >"$TMP/install.out" 2>"$TMP/install.err"; then
  fail 'trusted installation unexpectedly succeeded'
fi
grep -Fx 'bedit: secure installation is supported only on Linux' "$TMP/install.err" >/dev/null ||
  fail 'trusted installation did not fail closed clearly'
echo '[macos-policy][PASS] native metadata and library presentation supported; CLI mutation and installation fail closed'
