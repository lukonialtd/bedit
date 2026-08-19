#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-sudo-policy.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "[stage8f][FAIL] $*" >&2; exit 1; }

run_install() {
  DESTDIR="$TMP/root" BEDIT_RUST_BIN_DIR="$ROOT/target/debug" \
    "$ROOT/install_bedit.sh" --non-interactive --scope system --prefix /usr/local "$@" </dev/null >/dev/null
}

if run_install --sudo-history invalid 2>"$TMP/invalid.err"; then
  fail 'invalid sudo policy was accepted'
fi
grep -F 'root_and_user or root_only' "$TMP/invalid.err" >/dev/null || fail 'invalid policy diagnostic'
[ ! -e "$TMP/root/etc/bedit/config.toml" ] || fail 'invalid policy wrote config'

run_install
CONFIG="$TMP/root/etc/bedit/config.toml"
grep -Fx 'sudo_history = "root_and_user"' "$CONFIG" >/dev/null || fail 'unattended default is not root_and_user'
[ "$(stat -c %a "$CONFIG")" = 644 ] || fail 'config mode is not 0644'

printf 'site_name = "example"\nsudo_history = "root"\n' >"$CONFIG"
cp "$CONFIG" "$TMP/before"
run_install --sudo-history root_and_user
grep -Fx 'site_name = "example"' "$CONFIG" >/dev/null || fail 'unrelated config setting lost'
grep -Fx 'sudo_history = "root_and_user"' "$CONFIG" >/dev/null || fail 'root_and_user policy not persisted'
cmp -s "$TMP/before" "$CONFIG.previous" || fail 'existing config backup is not exact'

cp "$CONFIG" "$TMP/before-repeat"
run_install --sudo-history root_and_user
cmp -s "$TMP/before-repeat" "$CONFIG" || fail 'repeated install is not idempotent'

if command -v script >/dev/null 2>&1; then
  printf '2\n1\n2\n' | timeout 5 script -qec \
    "DESTDIR='$TMP/interactive' BEDIT_RUST_BIN_DIR='$ROOT/target/debug' '$ROOT/install_bedit.sh' --prefix /usr/local" \
    /dev/null >/dev/null
  grep -Fx 'sudo_history = "root_only"' "$TMP/interactive/etc/bedit/config.toml" >/dev/null || fail 'interactive selection not persisted'
fi

mkdir -p "$TMP/locked"
printf 'site_name = "safe"\nsudo_history = "root"\n' >"$TMP/locked/config.toml"
cp "$TMP/locked/config.toml" "$TMP/locked-before"
chmod 555 "$TMP/locked"
if DESTDIR="$TMP/root" BEDIT_CONFIG_DIR="$TMP/locked" BEDIT_RUST_BIN_DIR="$ROOT/target/debug" \
  "$ROOT/install_bedit.sh" --non-interactive --scope system --prefix /usr/local --sudo-history root_and_user >/dev/null 2>"$TMP/locked.err"; then
  fail 'installer unexpectedly replaced an unwritable config'
fi
cmp -s "$TMP/locked-before" "$TMP/locked/config.toml" || fail 'failed install truncated config'
chmod 755 "$TMP/locked"

DESTDIR="$TMP/spaced" BEDIT_RUST_BIN_DIR="$ROOT/target/debug" \
  "$ROOT/install_bedit.sh" --non-interactive --scope system --prefix '/opt/Bedit Tools' --sudo-history root_only </dev/null >/dev/null
[ -L "$TMP/spaced/opt/Bedit Tools/bin/bedit" ] || fail 'prefix containing spaces failed'

for name in bedit bed bvi bnvim bnano bpico bemacs bedit-ide; do
  [ -L "$TMP/root/usr/local/bin/$name" ] || fail "$name route missing"
done

mkdir -p "$TMP/runtime"
printf 'sudo_history = "wheel"\n' >"$TMP/runtime/config.toml"
if BEDIT_TESTING=1 BEDIT_SYSTEM_CONFIG="$TMP/runtime/config.toml" HOME="$TMP/runtime" \
  BEDIT_HOME="$TMP/runtime/store" "$ROOT/target/debug/bedit-rust" -ls >"$TMP/runtime/out" 2>"$TMP/runtime/err"; then
  fail 'malformed runtime policy was accepted'
fi
grep -F 'invalid sudo_history policy' "$TMP/runtime/err" >/dev/null || fail 'malformed runtime policy diagnostic'
[ ! -e "$TMP/runtime/store" ] || fail 'malformed runtime policy created a repository'

printf 'sudo_history = "root"\n' >"$CONFIG"
run_install
grep -Fx 'sudo_history = "root_only"' "$CONFIG" >/dev/null || fail 'legacy root was not canonicalized'
printf 'sudo_history = "user"\n' >"$CONFIG"
run_install
grep -Fx 'sudo_history = "root_and_user"' "$CONFIG" >/dev/null || fail 'legacy user was not canonicalized'

echo '[stage8f] installer sudo policy complete'
