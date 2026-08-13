#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
BIN="$ROOT/target/debug/bedit-rust"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-stage9.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "[stage9][FAIL] $*" >&2; exit 1; }

mkdir -p "$TMP/home" "$TMP/store"

# Bare non-TTY remains script-safe: usage, nonzero, and no terminal escapes.
set +e
HOME="$TMP/home" BEDIT_HOME="$TMP/store" "$BIN" </dev/null >"$TMP/plain.out" 2>"$TMP/plain.err"
plain_rc=$?
set -e
[ "$plain_rc" -eq 2 ] || fail 'bare non-TTY exit status'
grep -F 'GET:' "$TMP/plain.err" >/dev/null || fail 'bare non-TTY usage missing'
if LC_ALL=C grep "$(printf '\033')" "$TMP/plain.out" "$TMP/plain.err" >/dev/null; then
  fail 'bare non-TTY leaked terminal escapes'
fi

# Explicit CLI routing remains unchanged.
HOME="$TMP/home" BEDIT_HOME="$TMP/store" "$BIN" --help >"$TMP/help.out"
grep -F 'RESTORE:' "$TMP/help.out" >/dev/null || fail 'explicit CLI did not route to CLI'

# A bounded pseudo-terminal boundary proves startup, q handling, and clean exit.
command -v script >/dev/null 2>&1 || fail 'script(1) is required for TUI PTY boundary'
printf 'q' | timeout 5 script -qec \
  "stty rows 24 cols 80; HOME='$TMP/home' BEDIT_HOME='$TMP/store' TERM=xterm-256color '$BIN'" \
  "$TMP/typescript" >"$TMP/pty.out"
grep -F 'Bedit' "$TMP/typescript" >/dev/null || fail 'TUI did not render'

# Terminal cleanup occurs inside the PTY; a following shell command must work.
printf 'q' | timeout 5 script -qec \
  "stty rows 24 cols 80; HOME='$TMP/home' BEDIT_HOME='$TMP/store' TERM=xterm-256color '$BIN'; stty sane; printf TUI_CLEAN" \
  /dev/null >"$TMP/clean.out"
grep -F 'TUI_CLEAN' "$TMP/clean.out" >/dev/null || fail 'TUI did not exit cleanly'

# External editor suspension uses the shared protected wrapper, returns to the
# alternate screen, refreshes state, and retains the editor's status message.
mkdir -p "$TMP/edit/work" "$TMP/edit/home" "$TMP/edit/store"
printf 'one\n' >"$TMP/edit/work/a.txt"
cat >"$TMP/fake-editor" <<'EOF'
#!/bin/sh
printf '%s\n' "$FAKE_CONTENT" >"$FAKE_TARGET"
exit "${FAKE_EXIT:-0}"
EOF
chmod 755 "$TMP/fake-editor"
FAKE_CONTENT=two FAKE_TARGET="$TMP/edit/work/a.txt" BEDIT_EDITOR="$TMP/fake-editor" \
  HOME="$TMP/edit/home" BEDIT_HOME="$TMP/edit/store" BEDIT_SPLASH_MS=0 \
  "$ROOT/target/debug/bed-rust" "$TMP/edit/work/a.txt" >/dev/null 2>/dev/null
{ printf 'e'; sleep 1; printf 'q'; } | timeout 5 script -qec \
  "stty rows 24 cols 100; cd '$TMP/edit/work'; FAKE_CONTENT=three FAKE_EXIT=7 FAKE_TARGET='$TMP/edit/work/a.txt' BEDIT_EDITOR='$TMP/fake-editor' HOME='$TMP/edit/home' BEDIT_HOME='$TMP/edit/store' BEDIT_SPLASH_MS=0 TERM=xterm-256color '$BIN'" \
  "$TMP/editor-typescript" >/dev/null
HOME="$TMP/edit/home" BEDIT_HOME="$TMP/edit/store" "$BIN" -gbd "$TMP/edit/work/a.txt" 2 \
  | grep -Fx 'three' >/dev/null || fail 'editor return did not publish/refresh revision'
grep -F 'Editor exited with status 7' "$TMP/editor-typescript" >/dev/null || fail 'editor exit status not retained in UI'

echo '[stage9] TUI routing and lifecycle complete'
