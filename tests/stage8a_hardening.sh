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

# Installer preflights the complete Rust set and does not partially reroute.
mkdir -p "$TMP/fake-rust" "$TMP/prefix/bin" "$TMP/prefix/libexec/bedit"
for name in bedit bed bvi bnvim bnano bpico bemacs; do
  printf '#!/bin/sh\nexit 0\n' > "$TMP/fake-rust/$name-rust"
  chmod 755 "$TMP/fake-rust/$name-rust"
  ln -s "../libexec/bedit/old-$name" "$TMP/prefix/bin/$name"
done
printf '#!/bin/sh\nexit 0\n' > "$TMP/fake-rust/bedit-ide"; chmod 755 "$TMP/fake-rust/bedit-ide"
rm "$TMP/fake-rust/bemacs-rust"
set +e
BEDIT_CONFIG_DIR="$TMP/etc/bedit" BEDIT_RUST_BIN_DIR="$TMP/fake-rust" "$ROOT/install_bedit.sh" --prefix "$TMP/prefix" >"$TMP/install.out" 2>"$TMP/install.err"
install_rc=$?
set -e
[ "$install_rc" -ne 0 ] || fail 'installer accepted an incomplete Rust build'
for name in bedit bed bvi bnvim bnano bpico bemacs; do expect_link "$TMP/prefix/bin/$name" "../libexec/bedit/old-$name"; done

# A vanished current directory is an ordinary environment error, not a panic.
mkdir -p "$TMP/gone" "$TMP/cwd-home/store"
set +e
(cd "$TMP/gone" && rmdir "$TMP/gone" && HOME="$TMP/cwd-home" BEDIT_HOME="$TMP/cwd-home/store" "$RUST" -ls) >"$TMP/cwd.out" 2>"$TMP/cwd.err"
cwd_rc=$?
set -e
[ "$cwd_rc" -ne 0 ] && [ "$cwd_rc" -ne 101 ] || fail 'missing cwd error contract'
! grep -F 'panicked at' "$TMP/cwd.err" >/dev/null || fail 'panic text leaked for missing cwd'

# A watcher error terminates and reaps the editor.
mkdir -p "$TMP/wrapper/store/access" "$TMP/wrapper/store/backups" "$TMP/wrapper/work"
printf 'before\n' > "$TMP/wrapper/work/a.txt"
cat > "$TMP/failing-editor" <<'EOF'
#!/bin/sh
printf '%s\n' $$ > "$HARDEN_PID"
printf 'malformed\n' > "$HARDEN_STORE/access/bad::_::x::_::1::_::a"
printf 'after\n' > "$HARDEN_TARGET"
sleep 5
EOF
chmod 755 "$TMP/failing-editor"
set +e
HOME="$TMP/wrapper" BEDIT_HOME="$TMP/wrapper/store" BEDIT_EDITOR="$TMP/failing-editor" BEDIT_POLL_SECS=0.01 HARDEN_PID="$TMP/wrapper/editor.pid" HARDEN_TARGET="$TMP/wrapper/work/a.txt" HARDEN_STORE="$TMP/wrapper/store" timeout 2 "$WRAPPER" "$TMP/wrapper/work/a.txt" >/dev/null 2>"$TMP/wrapper/err"
wrapper_rc=$?
set -e
[ "$wrapper_rc" -ne 0 ] && [ "$wrapper_rc" -ne 124 ] || fail 'watcher failure did not return'
editor_pid=$(cat "$TMP/wrapper/editor.pid")
! kill -0 "$editor_pid" 2>/dev/null || fail 'editor survived wrapper failure'

# Failed restored-state publication rolls back the live file.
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
printf 'two\n' > "$WORK/a.txt"; chmod 500 "$STORE/access"
set +e
(cd "$WORK" && HOME="$BASE" BEDIT_HOME="$STORE" "$RUST" -rb a.txt 1) >/dev/null 2>"$BASE/restore.err"
restore_rc=$?
set -e
[ "$restore_rc" -ne 0 ] || fail 'restore succeeded without publication'
[ "$(cat "$WORK/a.txt")" = two ] || fail 'failed publication did not roll back live file'

echo '[stage8a] hardening complete'
