#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
[ "$(uname -s)" = Darwin ] || { echo '[stage8d][SKIP] real macOS host required' >&2; exit 77; }
command -v lsof >/dev/null || { echo '[stage8d][FAIL] lsof is required' >&2; exit 1; }
command -v python3 >/dev/null || { echo '[stage8d][FAIL] python3 is required' >&2; exit 1; }
TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-stage8d.XXXXXX")
trap 'chmod -R u+w "$TMP" 2>/dev/null || true; rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "[stage8d][FAIL] $1" >&2; exit 1; }
count() { find "$1/access" -type f -name "*::_::$2::_::*::_::a" | wc -l | tr -d ' '; }
assert_only_revision() {
  [ "$(find "$1/access" -type f | wc -l | tr -d ' ')" -eq 1 ] ||
    fail "$2 unrelated file entered repository"
}

run_bounded() {
  python3 - "$@" <<'PY'
import os, signal, subprocess, sys
p = subprocess.Popen(sys.argv[1:], start_new_session=True)
try:
    rc = p.wait(timeout=45)
except subprocess.TimeoutExpired:
    os.killpg(p.pid, signal.SIGKILL)
    p.wait()
    raise SystemExit(124)
raise SystemExit(rc)
PY
}

CLI="$ROOT/target/debug/bedit-rust"

real_vim() {
  VIM=$(command -v vim) || fail 'vim is required'
  BASE="$TMP/vim"; STORE="$BASE/store"; WORK="$BASE/work"
  mkdir -p "$STORE" "$WORK" "$BASE/home"
  printf 'explicit unchanged\n' > "$WORK/a.txt"
  # Keep the real descriptor open long enough for a separate lsof process to
  # observe it reliably; Vim otherwise opens and closes small files between
  # samples on fast hosted runners.
  awk 'BEGIN { for (i=0; i<1048576; i++) print "0123456789abcdef" }' > "$WORK/b.txt"
  cp "$WORK/b.txt" "$BASE/original"
  cat > "$BASE/session.vim" <<EOF
set nomore
edit b.txt
let deadline = reltimefloat(reltime()) + 20.0
while !filereadable('$BASE/discovered') && reltimefloat(reltime()) < deadline
  edit! b.txt
  sleep 50m
endwhile
if !filereadable('$BASE/discovered') | cquit 90 | endif
normal! ggccdynamic mac vim
write
quitall
EOF
  (cd "$WORK" && HOME="$BASE/home" BEDIT_HOME="$STORE" BEDIT_EDITOR="$VIM" \
    BEDIT_DISCOVERY_SECS=0.05 BEDIT_DISCOVERY_MARKER="$BASE/discovered" \
    BEDIT_DISCOVERY_EXPECT="$WORK/b.txt" run_bounded "$ROOT/target/debug/bvi-rust" \
    -Nu NONE -i NONE -n -es a.txt -S "$BASE/session.vim")
  [ "$(count "$STORE" b.txt)" -eq 1 ] || fail 'real macOS Vim revision count'
  assert_only_revision "$STORE" 'real macOS Vim'
  backup=$(find "$STORE/backups" -type f -name '*::_::b.txt::_::1::_::b')
  cmp "$BASE/original" "$backup" || fail 'real macOS Vim baseline'
  HOME="$BASE/home" BEDIT_HOME="$STORE" "$CLI" -gbd "$WORK/b.txt" 1 | grep -F 'dynamic mac vim' >/dev/null || fail 'Vim Rust render'
}

real_emacs() {
  EMACS=$(command -v emacs) || fail 'GNU Emacs is required'
  BASE="$TMP/emacs"; STORE="$BASE/store"; WORK="$BASE/work"
  mkdir -p "$STORE" "$WORK" "$BASE/home/.emacs.d"
  printf 'explicit unchanged\n' > "$WORK/a.txt"
  awk 'BEGIN { for (i=0; i<131072; i++) print "0123456789abcdef" }' > "$WORK/b.txt"
  cp "$WORK/b.txt" "$BASE/original"
  (cd "$WORK" && HOME="$BASE/home" BEDIT_HOME="$STORE" BEDIT_EDITOR="$EMACS" \
    BEDIT_DISCOVERY_SECS=0.05 BEDIT_DISCOVERY_MARKER="$BASE/discovered" \
    BEDIT_DISCOVERY_EXPECT="$WORK/b.txt" run_bounded "$ROOT/target/debug/bemacs-rust" \
    --quick --batch a.txt --eval "(let ((deadline (+ (float-time) 20))) (find-file \"b.txt\") (while (and (not (file-exists-p \"$BASE/discovered\")) (< (float-time) deadline)) (revert-buffer t t)) (unless (file-exists-p \"$BASE/discovered\") (error \"discovery deadline\")) (goto-char (point-min)) (insert \"dynamic mac emacs\\n\") (save-buffer) (kill-emacs 0))")
  [ "$(count "$STORE" b.txt)" -eq 1 ] || fail 'real macOS Emacs revision count'
  assert_only_revision "$STORE" 'real macOS Emacs'
  backup=$(find "$STORE/backups" -type f -name '*::_::b.txt::_::1::_::b')
  cmp "$BASE/original" "$backup" || fail 'real macOS Emacs baseline'
  HOME="$BASE/home" BEDIT_HOME="$STORE" "$CLI" -gbd "$WORK/b.txt" 1 | grep -F 'dynamic mac emacs' >/dev/null || fail 'Emacs Rust render'
}

real_nano() {
  NANO=$(command -v nano) || return 0
  python3 -c 'import pexpect' >/dev/null 2>&1 || fail 'Python pexpect is required for installed Nano verification'
  BASE="$TMP/nano"; STORE="$BASE/store"; WORK="$BASE/work"
  mkdir -p "$STORE" "$WORK" "$BASE/home"
  printf 'explicit unchanged\n' > "$WORK/a.txt"
  # Nano closes a Ctrl-R source immediately after reading it. Keep that real
  # descriptor open long enough for the separate lsof sampler to observe it.
  awk 'BEGIN { for (i=0; i<131072; i++) print "0123456789abcdef0123456789abcdef" }' > "$WORK/b.txt"
  cp "$WORK/b.txt" "$BASE/original"
  ROOT_ENV="$ROOT" NANO_ENV="$NANO" BASE_ENV="$BASE" STORE_ENV="$STORE" WORK_ENV="$WORK" python3 - <<'PY'
import os, pexpect, signal, time
cmd = os.path.join(os.environ['ROOT_ENV'], 'target/debug/bnano-rust')
env = os.environ.copy()
env.update(HOME=os.path.join(os.environ['BASE_ENV'], 'home'), BEDIT_HOME=os.environ['STORE_ENV'],
           BEDIT_EDITOR=os.environ['NANO_ENV'], BEDIT_DISCOVERY_SECS='0.05',
           BEDIT_DISCOVERY_MARKER=os.path.join(os.environ['BASE_ENV'], 'discovered'),
           BEDIT_DISCOVERY_EXPECT=os.path.join(os.environ['WORK_ENV'], 'b.txt'))
child = None
def expired(_signal, _frame):
    if child is not None and child.isalive():
        child.close(force=True)
    raise SystemExit('Nano boundary deadline exceeded')
signal.signal(signal.SIGALRM, expired)
signal.alarm(40)
child = pexpect.spawn(cmd, ['-I', '-F', '--nohelp', 'a.txt'], cwd=os.environ['WORK_ENV'], env=env,
                     encoding='utf-8', timeout=15)
child.expect('GNU nano')
deadline = time.time() + 20
marker = os.path.join(os.environ['BASE_ENV'], 'discovered')
active = False
while time.time() < deadline and not os.path.exists(marker):
    child.sendcontrol('r')
    child.send('b.txt\r')
    child.expect(r'\[ Read [0-9]+ lines \]')
    active = True
    sample_deadline = min(deadline, time.time() + 0.5)
    while time.time() < sample_deadline and not os.path.exists(marker):
        time.sleep(0.05)
    if not os.path.exists(marker):
        child.sendcontrol('x')
        active = False
        time.sleep(0.1)
if not os.path.exists(marker):
    raise SystemExit('watcher did not baseline Nano b.txt')
if not active:
    child.sendcontrol('r')
    child.send('b.txt\r')
    child.expect(r'\[ Read [0-9]+ lines \]')
child.sendcontrol('k')
child.send('dynamic mac nano\n')
child.sendcontrol('o')
child.expect('File Name to Write')
child.send('\r')
child.expect(r'\[ Wrote [0-9]+ lines \]')
for _ in range(2):
    child.sendcontrol('x')
child.expect(pexpect.EOF)
child.close()
if child.exitstatus != 0:
    raise SystemExit(f'Nano exit {child.exitstatus}')
PY
  [ "$(count "$STORE" b.txt)" -eq 1 ] || fail 'real macOS Nano revision count'
  assert_only_revision "$STORE" 'real macOS Nano'
  backup=$(find "$STORE/backups" -type f -name '*::_::b.txt::_::1::_::b')
  cmp "$BASE/original" "$backup" || fail 'real macOS Nano baseline'
  HOME="$BASE/home" BEDIT_HOME="$STORE" "$CLI" -gbd "$WORK/b.txt" 1 | grep -F 'dynamic mac nano' >/dev/null || fail 'Nano Rust render'
}

real_vim
real_emacs
real_nano

if pgrep -f 'bvi-rust|bemacs-rust|lsof -Fn -p' >/dev/null 2>&1; then
  fail 'stale editor or lsof process remains'
fi
echo '[stage8d] real macOS discovery complete'
