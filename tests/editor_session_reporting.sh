#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
BVI=${BEDIT_SESSION_BVI:-"$ROOT/target/debug/bvi-rust"}
CLI=${BEDIT_SESSION_CLI:-"$ROOT/target/debug/bedit-rust"}
TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-session-report.XXXXXX")
cleanup() {
  status=$?
  if [ "${BEDIT_KEEP_SESSION_REPORT_TMP:-0}" = 1 ] && [ "$status" -ne 0 ]; then
    echo "[session-report][DIAGNOSTIC] preserved $TMP" >&2
  else
    chmod -R u+w "$TMP" 2>/dev/null || true
    rm -rf "$TMP"
  fi
  return "$status"
}
trap cleanup EXIT HUP INT TERM
fail() { echo "[session-report][FAIL] $*" >&2; exit 1; }
count() { find "$1/dirs" -type l -name "$2::_::*::_::a" 2>/dev/null | wc -l; }
wait_for() { file=$1; tries=0; while [ ! -e "$file" ] && [ "$tries" -lt 300 ]; do sleep 0.01; tries=$((tries + 1)); done; [ -e "$file" ] || fail "timed out waiting for $file"; }
wait_count() {
  store=$1; leaf=$2; expected=$3; tries=0
  actual=$(count "$store" "$leaf")
  while [ "$actual" -lt "$expected" ] && [ "$tries" -lt 1000 ]; do
    sleep 0.01; tries=$((tries + 1))
    actual=$(count "$store" "$leaf")
  done
  [ "$actual" -eq "$expected" ] || fail "save $expected was not published (found $actual)"
}

BASE="$TMP/three"; mkdir -p "$BASE/work" "$BASE/store"
printf 'original\n' >"$BASE/work/demo.txt"
cat >"$BASE/editor" <<'EOF'
#!/bin/sh
for pair in '1 one' '2 two' '3 three'; do
  set -- $pair
  printf '%s\n' "$2" >"$SESSION_TARGET"
  sleep 0.08
  : >"$SESSION_SYNC/saved-$1"
  while [ ! -e "$SESSION_SYNC/continue-$1" ]; do sleep 0.01; done
done
exit "${SESSION_EXIT:-0}"
EOF
chmod 755 "$BASE/editor"; mkdir "$BASE/sync"
(cd "$BASE/work" && HOME="$BASE" BEDIT_HOME="$BASE/store" BEDIT_EDITOR="$BASE/editor" \
  BEDIT_POLL_SECS=0.005 SESSION_TARGET="$BASE/work/demo.txt" SESSION_SYNC="$BASE/sync" SESSION_EXIT=7 \
  "$BVI" demo.txt) >"$BASE/out" 2>"$BASE/err" & wrapper=$!
for n in 1 2 3; do
  wait_for "$BASE/sync/saved-$n"
  wait_count "$BASE/store" demo.txt "$n"
  ! grep -E 'accessed and edited|revisions captured|^--- |^\+\+\+ |^@@ ' "$BASE/out" >/dev/null || fail "save $n leaked routine output while editor was running"
  : >"$BASE/sync/continue-$n"
done
set +e; wait "$wrapper"; rc=$?; set -e
[ "$rc" -eq 7 ] || fail "editor exit status changed: $rc"
[ "$(count "$BASE/store" demo.txt)" -eq 3 ] || fail 'three saves did not create three revisions'
grep -F 'demo.txt: 3 revisions captured' "$BASE/out" >/dev/null || fail 'three-save summary missing'
[ "$(grep -c '^--- ' "$BASE/out")" -eq 1 ] || fail 'more than final diff was printed'
grep -F -- '-two' "$BASE/out" >/dev/null || fail 'final diff lacks prior state'
grep -F -- '+three' "$BASE/out" >/dev/null || fail 'final diff lacks final state'
! grep -F -- '-original' "$BASE/out" >/dev/null || fail 'first diff leaked at exit'

# No-save sessions create no revision/report; one-save sessions report one diff.
BASE="$TMP/no-save"; mkdir -p "$BASE/work" "$BASE/store"; printf 'same\n' >"$BASE/work/a.txt"
BEDIT_HOME="$BASE/store" HOME="$BASE" BEDIT_EDITOR=/bin/true "$BVI" "$BASE/work/a.txt" >"$BASE/out" 2>"$BASE/err"
[ "$(count "$BASE/store" a.txt)" -eq 0 ] || fail 'no-save session created a revision'
! grep -E 'captured|^--- ' "$BASE/out" >/dev/null || fail 'no-save session printed a report'

BASE="$TMP/one"; mkdir -p "$BASE/work" "$BASE/store"; printf 'before\n' >"$BASE/work/a.txt"
cat >"$BASE/editor" <<'EOF'
#!/bin/sh
printf 'after\n' >"$SESSION_TARGET"
EOF
chmod 755 "$BASE/editor"
BEDIT_HOME="$BASE/store" HOME="$BASE" BEDIT_EDITOR="$BASE/editor" SESSION_TARGET="$BASE/work/a.txt" "$BVI" "$BASE/work/a.txt" >"$BASE/out" 2>"$BASE/err"
[ "$(count "$BASE/store" a.txt)" -eq 1 ] || fail 'one-save revision count'
grep -F 'a.txt: 1 revision captured' "$BASE/out" >/dev/null || fail 'one-save summary'
[ "$(grep -c '^--- ' "$BASE/out")" -eq 1 ] || fail 'one-save final diff count'

# Multiple files are summarized independently and only each file's final diff is shown.
BASE="$TMP/multiple"; mkdir -p "$BASE/work" "$BASE/store"; printf 'a0\n' >"$BASE/work/a.txt"; printf 'b0\n' >"$BASE/work/b.txt"
cat >"$BASE/editor" <<'EOF'
#!/bin/sh
printf 'a1\n' >"$SESSION_A"; sleep 0.08
printf 'a2\n' >"$SESSION_A"; sleep 0.08
printf 'b1\n' >"$SESSION_B"; sleep 0.08
EOF
chmod 755 "$BASE/editor"
(cd "$BASE/work" && HOME="$BASE" BEDIT_HOME="$BASE/store" BEDIT_EDITOR="$BASE/editor" BEDIT_POLL_SECS=0.005 SESSION_A="$BASE/work/a.txt" SESSION_B="$BASE/work/b.txt" "$BVI" a.txt b.txt) >"$BASE/out" 2>"$BASE/err"
[ "$(count "$BASE/store" a.txt)" -eq 2 ] || fail 'multiple-file a revision count'
[ "$(count "$BASE/store" b.txt)" -eq 1 ] || fail 'multiple-file b revision count'
grep -F 'a.txt: 2 revisions captured' "$BASE/out" >/dev/null || fail 'multiple-file a summary'
grep -F 'b.txt: 1 revision captured' "$BASE/out" >/dev/null || fail 'multiple-file b summary'
[ "$(grep -c '^--- ' "$BASE/out")" -eq 2 ] || fail 'multiple-file final diff count'
grep -F -- '-a1' "$BASE/out" >/dev/null || fail 'multiple-file final a diff prior state'
grep -F -- '+a2' "$BASE/out" >/dev/null || fail 'multiple-file final a diff current state'
! grep -F -- '-a0' "$BASE/out" >/dev/null || fail 'multiple-file earlier a diff leaked'

# Diff-tool failure still preserves the backup and emits its warning only after exit.
BASE="$TMP/fallback"; mkdir -p "$BASE/work" "$BASE/store" "$BASE/bin" "$BASE/sync"; printf 'before\n' >"$BASE/work/a.txt"
cat >"$BASE/bin/diff" <<'EOF'
#!/bin/sh
exit 2
EOF
cat >"$BASE/editor" <<'EOF'
#!/bin/sh
printf 'preserved\n' >"$SESSION_TARGET"; sleep 0.08; : >"$SESSION_SYNC/saved"
while [ ! -e "$SESSION_SYNC/continue" ]; do sleep 0.01; done
EOF
chmod 755 "$BASE/bin/diff" "$BASE/editor"
(cd "$BASE/work" && PATH="$BASE/bin:/usr/bin:/bin" HOME="$BASE" BEDIT_HOME="$BASE/store" BEDIT_EDITOR="$BASE/editor" BEDIT_POLL_SECS=0.005 SESSION_TARGET="$BASE/work/a.txt" SESSION_SYNC="$BASE/sync" "$BVI" a.txt) >"$BASE/out" 2>"$BASE/err" & wrapper=$!
wait_for "$BASE/sync/saved"
wait_count "$BASE/store" a.txt 1
! grep -i 'backup-only revision' "$BASE/out" "$BASE/err" >/dev/null || fail 'fallback warning leaked into editor session'
: >"$BASE/sync/continue"; wait "$wrapper"
grep -F 'preserved backup-only revision 1' "$BASE/err" >/dev/null || fail 'deferred fallback warning missing'
[ ! -e "$BASE/store/edits/$(printf '%s' "$BASE/work" | sed 's,^/,,' | sed 's,/,_,g; s,[^A-Za-z0-9._-],_,g')::_::a.txt::_::1::_::d" ] || fail 'fallback unexpectedly published diff'

# The terminal guard restores modes before rendering the exit report.
if command -v script >/dev/null; then
  BASE="$TMP/terminal"; mkdir -p "$BASE/work" "$BASE/store"; printf 'before\n' >"$BASE/work/a.txt"
  cat >"$BASE/editor" <<'EOF'
#!/bin/sh
stty -echo
printf 'after\n' >"$SESSION_TARGET"
EOF
  chmod 755 "$BASE/editor"
  script -qec "cd '$BASE/work' && BEDIT_SPLASH_MS=0 HOME='$BASE' BEDIT_HOME='$BASE/store' BEDIT_EDITOR='$BASE/editor' SESSION_TARGET='$BASE/work/a.txt' '$BVI' a.txt; stty -a" /dev/null >"$BASE/out" 2>"$BASE/err"
  grep -F 'a.txt: 1 revision captured' "$BASE/out" >/dev/null || fail 'terminal-order summary missing'
  tr -d '\r' <"$BASE/out" | grep -E '(^|[;[:space:]])echo([;[:space:]]|$)' >/dev/null || fail 'terminal not restored before report returned'
fi

# A bounded real Vim PTY boundary reproduces three human-paced :w operations.
# The transcript is inspected while Vim is still alive, not only after exit.
REAL_VIM=${BEDIT_REAL_VIM:-/usr/bin/vim}
if [ -x "$REAL_VIM" ] && command -v python3 >/dev/null && python3 -c 'import pexpect' 2>/dev/null; then
  BASE="$TMP/real-vim"; mkdir -p "$BASE/work" "$BASE/store" "$BASE/home"; printf 'original\n' >"$BASE/work/demo.txt"
  [ "$(count "$BASE/store" demo.txt)" -eq 0 ] || fail 'real Vim history was not empty at start'
  ROOT_ENV="$ROOT" BASE_ENV="$BASE" REAL_VIM_ENV="$REAL_VIM" timeout --foreground --signal=TERM --kill-after=2 20 python3 - <<'PY'
import glob, os, pexpect, signal, time
signal.alarm(17)
root, base = os.environ['ROOT_ENV'], os.environ['BASE_ENV']
env = os.environ.copy()
env.update(HOME=base + '/home', BEDIT_HOME=base + '/store', BEDIT_EDITOR=os.environ['REAL_VIM_ENV'], BEDIT_SPLASH_MS='0', BEDIT_POLL_SECS='0.005')
log_path = base + '/live.log'
log = open(log_path, 'w', encoding='utf-8')
child = pexpect.spawn(root + '/target/debug/bvi-rust', ['-N', '-u', 'NONE', '-i', 'NONE', '-n', 'demo.txt'], cwd=base + '/work', env=env, encoding='utf-8', timeout=8)
child.logfile_read = log
time.sleep(.4)
for expected, content in enumerate(('one', 'two', 'three'), 1):
    child.send('\x1bggcc' + content + '\x1b:w\r')
    child.expect('written')
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        count = len(glob.glob(base + '/store/access/*::_::demo.txt::_::*::_::a'))
        if count >= expected: break
        time.sleep(.02)
    if count != expected:
        records = sorted(glob.glob(base + '/store/access/*::_::demo.txt::_::*::_::a'))
        rendered = []
        for record in records:
            fields = os.path.basename(record).split('::_::')
            revision = fields[-2]
            backup = glob.glob(base + '/store/backups/*::_::demo.txt::_::' + revision + '::_::b')
            diff = glob.glob(base + '/store/edits/*::_::demo.txt::_::' + revision + '::_::d')
            rendered.append((revision,
                open(backup[0], 'rb').read() if backup else b'<missing>',
                open(diff[0], 'rb').read() if diff else b'<missing>'))
        raise SystemExit(f'expected revision {expected}, found {count}; records={rendered!r}')
    log.flush()
    live = open(log_path, encoding='utf-8', errors='replace').read()
    if 'revisions captured' in live or 'accessed and edited' in live or '\n--- ' in live:
        raise SystemExit(f'routine Bedit output leaked after save {expected}')
child.send('\x1b:q\r')
child.expect(pexpect.EOF)
child.close(); log.close()
if child.exitstatus != 0: raise SystemExit(f'Vim wrapper exit {child.exitstatus}')
PY
  [ "$(count "$BASE/store" demo.txt)" -eq 3 ] || fail 'real Vim did not capture exactly three revisions'
  grep -F 'demo.txt: 3 revisions captured' "$BASE/live.log" >/dev/null || fail 'real Vim exit summary missing'
  [ "$(tr -d '\r' <"$BASE/live.log" | grep -c '^--- ')" -eq 1 ] || fail 'real Vim did not emit exactly one final diff'
  tr -d '\r' <"$BASE/live.log" | grep -F -- '-two' >/dev/null || fail 'real Vim final diff lacks prior save'
  tr -d '\r' <"$BASE/live.log" | grep -F -- '+three' >/dev/null || fail 'real Vim final diff lacks final save'
  echo '[session-report] real Vim three-save boundary complete'
else
  echo '[session-report][SKIP] real Vim PTY prerequisites unavailable' >&2
fi

echo '[session-report] deferred reporting complete'
