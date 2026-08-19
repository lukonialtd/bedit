#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d /tmp/bedit-stage7.XXXXXX)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
mkdir -p "$TMP/fake-rust" "$TMP/prefix"
fail() { echo "[stage7][FAIL] $1" >&2; exit 1; }
expect_link() { [ "$(readlink "$1")" = "$2" ] || fail "unexpected link $1"; }

for name in bedit bed bvi bnvim bnano bpico bemacs; do
  printf '#!/bin/sh\nprintf "rust:%s:%%s\\n" "$*"\n' "$name" > "$TMP/fake-rust/$name-rust"
  chmod 755 "$TMP/fake-rust/$name-rust"
  output=$(BEDIT_RUST_BIN_DIR="$TMP/fake-rust" "$ROOT/bin/$name" marker)
  [ "$output" = "rust:$name:marker" ] || fail "repo $name did not route to Rust"
done
printf '#!/bin/sh\nprintf "ide:%%s\n" "$*"\n' > "$TMP/fake-rust/bedit-ide"; chmod 755 "$TMP/fake-rust/bedit-ide"

BEDIT_CONFIG_DIR="$TMP/etc/bedit" BEDIT_RUST_BIN_DIR="$TMP/fake-rust" "$ROOT/install_bedit.sh" --prefix "$TMP/prefix"
BEDIT_CONFIG_DIR="$TMP/etc/bedit" BEDIT_RUST_BIN_DIR="$TMP/fake-rust" "$ROOT/install_bedit.sh" --prefix "$TMP/prefix"
for name in bedit bed bvi bnvim bnano bpico bemacs; do
  expect_link "$TMP/prefix/bin/$name" "../libexec/bedit/current/$name-rust"
  [ "$("$TMP/prefix/bin/$name" marker)" = "rust:$name:marker" ] || fail "installed $name routing"
done
expect_link "$TMP/prefix/bin/bedit-ide" "../libexec/bedit/current/bedit-ide"

set +e
"$ROOT/install_bedit.sh" --prefix "$TMP/prefix" --implementation rust --no-copy >/dev/null 2>&1
rc=$?
set -e
[ "$rc" -eq 2 ] || fail 'obsolete implementation selector remains accepted'

echo '[stage7] Rust routing complete'
