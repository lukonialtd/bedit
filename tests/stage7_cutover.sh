#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d /tmp/bedit-stage7.XXXXXX)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
mkdir -p "$TMP/fake-rust" "$TMP/prefix"

fail() { echo "[stage7][FAIL] $1" >&2; exit 1; }
expect_link() { [ "$(readlink "$1")" = "$2" ] || fail "unexpected link $1"; }

for name in bedit bed bvi bnano bpico bemacs; do
  rust_name=$name-rust
  cat > "$TMP/fake-rust/$rust_name" <<EOF
#!/bin/sh
printf 'rust:$name:%s\n' "\$*"
EOF
  chmod 755 "$TMP/fake-rust/$rust_name"
done

# Repo-local defaults route to Rust without falling back to Perl.
for name in bedit bed bvi bnano bpico bemacs; do
  output=$(BEDIT_RUST_BIN_DIR="$TMP/fake-rust" "$ROOT/bin/$name" marker)
  [ "$output" = "rust:$name:marker" ] || fail "repo $name did not route to Rust"
  [ -x "$ROOT/bin/$name-perl" ] || fail "missing explicit $name-perl"
done
set +e
BEDIT_RUST_BIN_DIR="$TMP/missing" "$ROOT/bin/bedit" --help >"$TMP/no-fallback.out" 2>"$TMP/no-fallback.err"
no_fallback_rc=$?
set -e
[ "$no_fallback_rc" -ne 0 ] || fail 'Rust failure silently fell back to Perl'

# Isolated installation is idempotent and defaults to Rust.
BEDIT_RUST_BIN_DIR="$TMP/fake-rust" "$ROOT/install_bedit.sh" --prefix "$TMP/prefix" --implementation rust
BEDIT_RUST_BIN_DIR="$TMP/fake-rust" "$ROOT/install_bedit.sh" --prefix "$TMP/prefix" --implementation rust
for name in bedit bed bvi bnano bpico bemacs; do
  expect_link "$TMP/prefix/bin/$name" "../libexec/bedit/$name-rust"
  expect_link "$TMP/prefix/bin/$name-perl" "../libexec/bedit/$name-perl"
  output=$("$TMP/prefix/bin/$name" marker)
  [ "$output" = "rust:$name:marker" ] || fail "installed $name did not route to Rust"
  perl -c "$TMP/prefix/bin/$name-perl" >/dev/null
done

# Rollback and re-cutover change routing only, never repository data.
mkdir -p "$TMP/repository"
printf 'repository sentinel\n' > "$TMP/repository/data"
before=$(cksum "$TMP/repository/data")
"$ROOT/install_bedit.sh" --prefix "$TMP/prefix" --implementation perl --no-copy
for name in bedit bed bvi bnano bpico bemacs; do
  expect_link "$TMP/prefix/bin/$name" "../libexec/bedit/$name-perl"
done
[ "$(cksum "$TMP/repository/data")" = "$before" ] || fail 'rollback changed repository data'
"$ROOT/install_bedit.sh" --prefix "$TMP/prefix" --implementation rust --no-copy
for name in bedit bed bvi bnano bpico bemacs; do
  expect_link "$TMP/prefix/bin/$name" "../libexec/bedit/$name-rust"
done

# Existing parity matrices are the semantic shadow: CLI read/mutate operations,
# all wrappers, safety divergences, and Perl/Rust repository interoperability.
BEDIT_RUST_BIN="$ROOT/target/debug/bedit-rust" "$ROOT/tests/stage4_parity.sh"
BEDIT_RUST_BIN="$ROOT/target/debug/bedit-rust" "$ROOT/tests/stage5_parity.sh"
BEDIT_RUST_WRAPPER_DIR="$ROOT/target/debug" "$ROOT/tests/stage6_parity.sh"

# The no-TUI cutover boundary remains in force. Stage 8B owns dynamic-discovery
# scope checks now that Linux bvi discovery is approved.
if rg -n 'ratatui|crossterm' "$ROOT/src" "$ROOT/install_bedit.sh" \
  "$ROOT/bin/bedit" "$ROOT/bin/bed" "$ROOT/bin/bvi" "$ROOT/bin/bnano" "$ROOT/bin/bpico" "$ROOT/bin/bemacs" \
  "$ROOT/bin/bedit-perl" "$ROOT/bin/bed-perl" "$ROOT/bin/bvi-perl" "$ROOT/bin/bnano-perl" "$ROOT/bin/bpico-perl" "$ROOT/bin/bemacs-perl" >/dev/null; then
  fail 'bare-bedit TUI work entered the Stage 7 cutover surface'
fi

echo '[stage7] cutover complete'
