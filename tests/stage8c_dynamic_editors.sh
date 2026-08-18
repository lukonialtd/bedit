#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
CLI="$ROOT/target/debug/bedit-rust"
TMP=$(mktemp -d /tmp/bedit-stage8c.XXXXXX)
trap 'chmod -R u+w "$TMP" 2>/dev/null || true; rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "[stage8c][FAIL] $1" >&2; exit 1; }
count() { find "$1/access" -type f -name "*::_::$2::_::*::_::a" | wc -l; }
assert_real_editor() {
  name=$1 path=$2
  if [ -z "$path" ] || [ ! -x "$path" ]; then
    fail "real $name unavailable"
  fi
  if LC_ALL=C grep -a -m 1 'Bedit transparent editor shim' "$path" >/dev/null 2>&1; then
    fail "resolved $name is a Bedit shim: $path"
  fi
}
real_editor() {
  name=$1
  path=$(PATH=/usr/bin:/bin command -v "$name" 2>/dev/null || true)
  assert_real_editor "$name" "$path"
  printf '%s\n' "$path"
}

run_nano_family() {
  wrapper=$1 editor=$2 label=$3 saves=$4
  echo "[stage8c] real $label"
  base="$TMP/$label" store="$TMP/$label/store" work="$TMP/$label/work"
  mkdir -p "$store" "$work" "$base/home"
  printf 'explicit unchanged\n' > "$work/a.txt"
  awk 'BEGIN { for (i = 0; i < 4096; i++) print "0123456789abcdef0123456789abcdef" }' > "$work/b.txt"
  cp "$work/b.txt" "$base/original-b.txt"
  ROOT_ENV=$ROOT WRAPPER_ENV=$wrapper EDITOR_ENV=$editor BASE_ENV=$base STORE_ENV=$store WORK_ENV=$work SAVE_COUNT_ENV=$saves timeout --foreground --signal=TERM --kill-after=2 25 python3 - <<'PY'
import os, pexpect, signal, time
signal.alarm(20)
cmd = os.path.join(os.environ['ROOT_ENV'], 'target/debug', os.environ['WRAPPER_ENV'] + '-rust')
env = os.environ.copy()
env.update(HOME=os.path.join(os.environ['BASE_ENV'], 'home'), BEDIT_HOME=os.environ['STORE_ENV'],
           BEDIT_EDITOR=os.environ['EDITOR_ENV'], BEDIT_POLL_SECS='0.005', BEDIT_DISCOVERY_SECS='0.001',
           BEDIT_DISCOVERY_MARKER=os.path.join(os.environ['BASE_ENV'], 'discovered'),
           BEDIT_DISCOVERY_EXPECT=os.path.join(os.environ['WORK_ENV'], 'b.txt'))
child = pexpect.spawn(cmd, ['-I', '-F', '--nohelp', 'a.txt'], cwd=os.environ['WORK_ENV'], env=env,
                     encoding='utf-8', timeout=15)
child.expect('GNU nano')
deadline = time.time() + 10
marker = os.path.join(os.environ['BASE_ENV'], 'discovered')
opened = 0
while time.time() < deadline and not os.path.exists(marker):
    child.sendcontrol('r')
    child.send('b.txt\r')
    child.expect(r'\[ Read 4096 lines \]')
    opened += 1
    time.sleep(0.01)
if not os.path.exists(marker):
    raise SystemExit('watcher did not baseline Nano b.txt')
child.sendcontrol('k')
child.send('dynamic nano save\nrendered state')
child.sendcontrol('o')
child.send('\r')
if int(os.environ['SAVE_COUNT_ENV']) == 2:
    child.sendcontrol('k')
    child.send('dynamic nano save two\nrendered final state')
    child.sendcontrol('o')
    child.send('\r')
for _ in range(opened + 1):
    child.sendcontrol('x')
child.expect(pexpect.EOF)
child.close()
if child.exitstatus != 0:
    raise SystemExit(f'editor exit {child.exitstatus}')
PY
  [ "$(count "$store" a.txt)" -eq 0 ] || fail "$label unchanged a.txt revision count"
  [ "$(count "$store" b.txt)" -eq "$saves" ] || fail "$label b.txt revision count"
  backup=$(find "$store/backups" -type f -name '*::_::b.txt::_::1::_::b')
  cmp "$base/original-b.txt" "$backup" || fail "$label pre-edit baseline"
  HOME="$base/home" BEDIT_HOME="$store" "$CLI" -gbd "$work/b.txt" "$saves" > "$base/rust"
  if [ "$saves" -eq 2 ]; then
    grep -F 'dynamic nano save two' "$base/rust" >/dev/null || fail "$label Rust render"
  else
    grep -F 'dynamic nano save' "$base/rust" >/dev/null || fail "$label Rust render"
  fi
  if pgrep -f "$base.*nano" >/dev/null 2>&1; then
    fail "$label stale process"
  fi
}

CASE=${BEDIT_STAGE8C_CASE-all}

if [ "$CASE" = all ] || [ "$CASE" = nano ]; then
  NANO=${BEDIT_REAL_NANO:-$(real_editor nano)}
  assert_real_editor nano "$NANO"
  echo "[stage8c] resolved real nano: $NANO"
  run_nano_family bnano "$NANO" nano-one 1
  run_nano_family bnano "$NANO" nano-repeat 2
fi

# On this host pico resolves to GNU Nano but runs in Pico-compatibility mode.
# Its read-file flow inserts into the current buffer rather than opening a second
# named editing buffer, so there is no applicable same-session target to track.
if [ "$CASE" = all ] || [ "$CASE" = pico ]; then
  PICO=$(real_editor pico)
  NANO=${NANO:-${BEDIT_REAL_NANO:-$(real_editor nano)}}
  [ "$(readlink -f "$PICO")" = "$(readlink -f "$NANO")" ] || fail 'unexpected Pico implementation'
  timeout --foreground --signal=TERM --kill-after=2 5 "$PICO" --version | grep -F 'GNU nano' >/dev/null || fail 'Pico compatibility identity'
fi

# GNU Emacs owns the second file descriptor while find-file reads it; after the
# baseline scan, ordinary save-buffer and wrapper final flush use the same watcher.
if [ "$CASE" = all ] || [ "$CASE" = emacs ]; then
EMACS=$(real_editor emacs)
echo "[stage8c] resolved real emacs: $EMACS"
BASE="$TMP/emacs"; STORE="$BASE/store"; WORK="$BASE/work"
mkdir -p "$STORE" "$WORK" "$BASE/home/.emacs.d"
printf 'explicit unchanged\n' > "$WORK/a.txt"
awk 'BEGIN { for (i = 0; i < 262144; i++) print "0123456789abcdef0123456789abcdef" }' > "$WORK/b.txt"
cp "$WORK/b.txt" "$BASE/original-b.txt"
(cd "$WORK" && HOME="$BASE/home" BEDIT_HOME="$STORE" BEDIT_EDITOR="$EMACS" \
 BEDIT_POLL_SECS=0.005 BEDIT_DISCOVERY_SECS=0.001 BEDIT_DISCOVERY_MARKER="$BASE/discovered" \
 BEDIT_DISCOVERY_EXPECT="$WORK/b.txt" \
 timeout --foreground --signal=TERM --kill-after=2 25 "$ROOT/target/debug/bemacs-rust" --quick --batch a.txt \
 --eval "(let ((deadline (+ (float-time) 15))) (find-file \"b.txt\") (while (and (not (file-exists-p \"$BASE/discovered\")) (< (float-time) deadline)) (revert-buffer t t)) (unless (file-exists-p \"$BASE/discovered\") (error \"Bedit discovery deadline exceeded\")) (goto-char (point-min)) (insert \"dynamic emacs save\\nrendered state\\n\") (save-buffer) (kill-emacs 0))") > "$BASE/out" 2> "$BASE/err"
if [ "$(count "$STORE" b.txt)" -ne 1 ]; then
  find "$STORE" -type f >&2
  cat "$BASE/discovered" >&2
  cat "$BASE/out" "$BASE/err" >&2
  fail 'Emacs b.txt revision count'
fi
backup=$(find "$STORE/backups" -type f -name '*::_::b.txt::_::1::_::b')
cmp "$BASE/original-b.txt" "$backup" || fail 'Emacs pre-edit baseline'
HOME="$BASE/home" BEDIT_HOME="$STORE" "$CLI" -gbd "$WORK/b.txt" 1 > "$BASE/rust"
grep -F 'dynamic emacs save' "$BASE/rust" >/dev/null || fail 'Emacs Rust render'
if find "$STORE/access" -type f | grep -E '(\.emacs|site-lisp|autoload|\.#[^/]*|#[^/]*#|~)' >/dev/null; then fail 'Emacs artifact tracked'; fi
fi

# GNU ed reads and closes a newly named file synchronously before accepting the
# next command. Its process exposes no stable target FD, so same-session discovery
# is not applicable to polling /proc; explicit-file behavior remains Stage 6.
if [ "$CASE" = all ] || [ "$CASE" = ed ]; then
  ED_WORK="$TMP/ed-work"
  mkdir -p "$ED_WORK"
  printf 'explicit\n' > "$ED_WORK/a.txt"
  printf 'second\n' > "$ED_WORK/b.txt"
  timeout --foreground --signal=TERM --kill-after=2 5 strace -f -e trace=openat,close -o "$TMP/ed.trace" sh -c "printf 'e $ED_WORK/b.txt\\nq\\n' | $(command -v ed) $ED_WORK/a.txt >/dev/null" || true
  grep -F "$ED_WORK/b.txt" "$TMP/ed.trace" >/dev/null || fail 'ed capability probe did not open b.txt'
fi

echo '[stage8c] dynamic editors complete'
