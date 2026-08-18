#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
VIM=${BEDIT_TEST_VIM:-/usr/bin/vim}
REPEATS=${BEDIT_HUMAN_JOURNEY_REPEATS:-1}
case $REPEATS in *[!0-9]*|'') echo '[real-vim-human][FAIL] invalid repeat count' >&2; exit 2;; esac
[ "$REPEATS" -gt 0 ] || { echo '[real-vim-human][FAIL] repeat count must be positive' >&2; exit 2; }
[ -x "$VIM" ] || { echo '[real-vim-human][FAIL] Vim is unavailable' >&2; exit 77; }
TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-real-vim-human.XXXXXX")
TMP=$(CDPATH= cd -- "$TMP" && pwd -P)
trap 'chmod -R u+w "$TMP" 2>/dev/null || true; rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "[real-vim-human][FAIL] run $run: $*" >&2; exit 1; }
count() { find "$1/access" -type f -name "*::_::$2::_::*::_::a" | wc -l | tr -d ' '; }

run=1
while [ "$run" -le "$REPEATS" ]; do
  BASE="$TMP/run-$run"; WORK="$BASE/work"; STORE="$BASE/store"
  mkdir -p "$WORK" "$STORE" "$BASE/home"
  [ -z "$(find "$STORE" -mindepth 1 -print -quit)" ] || fail 'repository was not clean at start'
  for file in a b c; do
    printf '%s before\n' "$file" >"$WORK/$file.txt"
    cp "$WORK/$file.txt" "$BASE/$file.before"
  done
  ROOT_ENV=$ROOT BASE_ENV=$BASE WORK_ENV=$WORK STORE_ENV=$STORE VIM_ENV=$VIM \
    timeout --foreground --signal=TERM --kill-after=2 30 python3 - <<'PY' >"$BASE/out" 2>"$BASE/err" || {
import os, pathlib, pexpect, time

base = pathlib.Path(os.environ['BASE_ENV'])
work = pathlib.Path(os.environ['WORK_ENV'])
env = os.environ.copy()
env.update(HOME=str(base / 'home'), BEDIT_HOME=os.environ['STORE_ENV'],
           BEDIT_EDITOR=os.environ['VIM_ENV'], BEDIT_TESTING='1',
           TERM='xterm-256color',
           BEDIT_POLL_SECS='0.01', BEDIT_DISCOVERY_SECS='0.01',
           BEDIT_DISCOVERY_MARKER=str(base / 'discovered'),
           BEDIT_SESSION_TRACE=str(base / 'trace'),
           BEDIT_PUBLICATION_MARKER=str(base / 'publications'))
child = pexpect.spawn(str(pathlib.Path(os.environ['ROOT_ENV']) / 'target/debug/bvi-rust'),
                     ['-N', '-u', 'NONE', '-i', 'NONE', '-n', 'a.txt'],
                     cwd=str(work), env=env, encoding='utf-8', timeout=15)
child.setwinsize(24, 100)
pty_log = (base / 'pty.log').open('w')
child.logfile_read = pty_log
child.expect('a.txt')
# The filename appears in Vim's status line before the initial screen redraw is
# complete on Apple Vim.  Wait for Vim to make the cursor visible so commands
# cannot be consumed while terminal initialization is still in progress.
child.expect('\x1b\\[\\?25h')

def command(text):
    child.sendcontrol('[')
    child.send(':')
    child.send(text)
    child.sendcontrol('m')

def wait_lines(path, expected):
    deadline = time.time() + 10
    while time.time() < deadline:
        lines = path.read_text().splitlines() if path.exists() else []
        if len(lines) == expected:
            return
        if len(lines) > expected:
            raise RuntimeError(f'{path.name}: expected {expected}, found {len(lines)}')
        time.sleep(0.01)
    raise RuntimeError(f'{path.name}: timed out waiting for {expected}')

def wait_discovery(path):
    marker = base / 'discovered'
    deadline = time.time() + 10
    while time.time() < deadline:
        if marker.exists() and str(path) in marker.read_text().splitlines():
            return
        time.sleep(0.01)
    raise RuntimeError(f'discovery timed out for {path}')

command("call setline(1, 'a save one') | write")
wait_lines(base / 'publications', 1)
command('split b.txt')
wait_discovery(work / 'b.txt')
command("call setline(1, 'b saved') | write")
wait_lines(base / 'publications', 2)
command('vsplit c.txt')
wait_discovery(work / 'c.txt')
command("call setline(1, 'c saved') | write")
wait_lines(base / 'publications', 3)
command('buffer a.txt')
command("call setline(1, 'a save two') | write")
wait_lines(base / 'publications', 4)
command('quitall')
child.expect(pexpect.EOF)
child.close()
pty_log.close()
if child.exitstatus != 0:
    raise RuntimeError(f'Vim exited {child.exitstatus}')
PY
      sed -n '1,120p' "$BASE/err" >&2
      [ ! -f "$BASE/discovered" ] || { echo 'discovered:' >&2; sed -n '1,40p' "$BASE/discovered" >&2; }
      echo 'access records:' >&2
      find "$STORE/access" -type f -print 2>/dev/null >&2 || true
      find "$BASE" -maxdepth 4 -type f -print >&2 || true
      [ ! -f "$BASE/trace" ] || { echo 'session trace:' >&2; sed -n '1,80p' "$BASE/trace" >&2; }
      [ ! -f "$BASE/pty.log" ] || { echo 'PTY output:' >&2; sed -n '1,120p' "$BASE/pty.log" >&2; }
      fail 'bounded editor journey failed'
    }
  [ "$(count "$STORE" a.txt)" -eq 2 ] || fail 'a.txt revision count'
  [ "$(count "$STORE" b.txt)" -eq 1 ] || fail 'b.txt revision count'
  [ "$(count "$STORE" c.txt)" -eq 1 ] || fail 'c.txt revision count'
  cmp "$BASE/a.before" "$(find "$STORE/backups" -name '*::_::a.txt::_::1::_::b')" >/dev/null || fail 'a.txt baseline'
  grep -Fx "$WORK/b.txt" "$BASE/discovered" >/dev/null || fail 'b.txt discovery acknowledgement'
  grep -Fx "$WORK/c.txt" "$BASE/discovered" >/dev/null || fail 'c.txt discovery acknowledgement'
  ! find "$STORE" -type f -name '.bedit-*' ! -name '.bedit-publication.lock' | grep -q . || fail 'staging residue'
  pgrep -f "$BASE.*vim" >/dev/null 2>&1 && fail 'stale editor process'
  run=$((run + 1))
done
echo "[real-vim-human][PASS] repeats=$REPEATS exact-a=2 exact-b=1 exact-c=1"
