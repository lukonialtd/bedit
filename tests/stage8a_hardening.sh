#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
RUST="$ROOT/target/debug/bedit-rust"
WRAPPER="$ROOT/target/debug/bed-rust"
TMP=$(mktemp -d /tmp/bedit-stage8a.XXXXXX)
trap 'chmod -R u+w "$TMP" 2>/dev/null || true; rm -rf "$TMP"' EXIT HUP INT TERM

fail() { echo "[stage8a][FAIL] $1" >&2; exit 1; }
expect_link() { [ "$(readlink "$1")" = "$2" ] || fail "unexpected link $1"; }
key() { printf '%s' "$1" | sed 's,^/,,' | sed 's,/,_,g; s,[^A-Za-z0-9._-],_,g'; }

# Installer routing is all-or-nothing when a requested implementation is absent.
mkdir -p "$TMP/fake-rust" "$TMP/prefix"
for name in bedit bed bvi bnano bpico bemacs; do
  printf '#!/bin/sh\nexit 0\n' > "$TMP/fake-rust/$name-rust"
  chmod 755 "$TMP/fake-rust/$name-rust"
done
BEDIT_RUST_BIN_DIR="$TMP/fake-rust" "$ROOT/install_bedit.sh" --prefix "$TMP/prefix" --implementation perl
rm "$TMP/prefix/libexec/bedit/bemacs-rust"
set +e
"$ROOT/install_bedit.sh" --prefix "$TMP/prefix" --implementation rust --no-copy >"$TMP/install.out" 2>"$TMP/install.err"
install_rc=$?
set -e
[ "$install_rc" -ne 0 ] || fail 'installer accepted an incomplete Rust installation'
for name in bedit bed bvi bnano bpico bemacs; do
  expect_link "$TMP/prefix/bin/$name" "../libexec/bedit/$name-perl"
done

# A vanished current directory is an ordinary environment error, not a panic.
mkdir -p "$TMP/gone" "$TMP/cwd-home/store"
set +e
(cd "$TMP/gone" && rmdir "$TMP/gone" && HOME="$TMP/cwd-home" BEDIT_HOME="$TMP/cwd-home/store" "$RUST" -ls) >"$TMP/cwd.out" 2>"$TMP/cwd.err"
cwd_rc=$?
set -e
[ "$cwd_rc" -ne 0 ] || fail 'listing unexpectedly succeeded without a current directory'
[ "$cwd_rc" -ne 101 ] || fail 'listing panicked without a current directory'
! grep -F 'panicked at' "$TMP/cwd.err" >/dev/null || fail 'panic text leaked for missing cwd'

# A watcher error must terminate and reap the editor instead of orphaning it.
mkdir -p "$TMP/wrapper/store/access" "$TMP/wrapper/store/backups" "$TMP/wrapper/work"
printf 'before\n' > "$TMP/wrapper/work/a.txt"
cat > "$TMP/failing-editor" <<'EOF'
#!/bin/sh
set -eu
printf '%s\n' $$ > "$HARDEN_PID"
printf 'after\n' > "$HARDEN_TARGET"
printf 'malformed\n' > "$HARDEN_STORE/access/bad::_::x::_::1::_::a"
sleep 5
EOF
chmod 755 "$TMP/failing-editor"
set +e
HOME="$TMP/wrapper" BEDIT_HOME="$TMP/wrapper/store" BEDIT_EDITOR="$TMP/failing-editor" BEDIT_POLL_SECS=0.01 \
  HARDEN_PID="$TMP/wrapper/editor.pid" HARDEN_TARGET="$TMP/wrapper/work/a.txt" HARDEN_STORE="$TMP/wrapper/store" \
  timeout 2 "$WRAPPER" "$TMP/wrapper/work/a.txt" >"$TMP/wrapper/out" 2>"$TMP/wrapper/err"
wrapper_rc=$?
set -e
[ "$wrapper_rc" -ne 0 ] || fail 'wrapper ignored a watcher repository error'
[ "$wrapper_rc" -ne 124 ] || fail 'wrapper did not return after watcher error'
editor_pid=$(cat "$TMP/wrapper/editor.pid")
if kill -0 "$editor_pid" 2>/dev/null; then
  kill -KILL "$editor_pid" 2>/dev/null || true
  fail 'editor survived wrapper failure'
fi

# If restored-state publication fails after replacement, restore the prior live bytes.
BASE="$TMP/restore"; STORE="$BASE/store"; WORK="$BASE/work"
mkdir -p "$STORE/access" "$STORE/backups" "$STORE/edits" "$STORE/dirs" "$STORE/tags" "$WORK"
k=$(key "$WORK"); mkdir -p "$STORE/dirs/$k"; printf '%s\n' "$WORK" > "$STORE/dirs/$k/.branch"
for rev in 1 2; do
  stem="$k::_::a.txt::_::$rev::_::"
  printf '1700000000\t2023-11-14 00:00:00 +0000\t%s/a.txt\tvi\n' "$WORK" > "$STORE/access/${stem}a"
  if [ "$rev" -eq 1 ]; then printf 'one\n' > "$STORE/backups/${stem}b"; else printf 'two\n' > "$STORE/backups/${stem}b"; fi
  ln -s "$STORE/access/${stem}a" "$STORE/dirs/$k/a.txt::_::$rev::_::a"
  ln -s "$STORE/backups/${stem}b" "$STORE/dirs/$k/a.txt::_::$rev::_::b"
done
printf 'two\n' > "$WORK/a.txt"
chmod 500 "$STORE/access"
set +e
(cd "$WORK" && HOME="$BASE" BEDIT_HOME="$STORE" "$RUST" -rb a.txt 1) >"$BASE/restore.out" 2>"$BASE/restore.err"
restore_rc=$?
set -e
[ "$restore_rc" -ne 0 ] || fail 'restore succeeded without publishing restored state'
[ "$(cat "$WORK/a.txt")" = two ] || fail 'failed publication did not roll back live file'

echo '[stage8a] hardening complete'
