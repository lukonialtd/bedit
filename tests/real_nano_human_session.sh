#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
NANO=${BEDIT_REAL_NANO:-$(PATH=/usr/bin:/bin command -v nano 2>/dev/null || true)}
WRAPPER=${BEDIT_NANO_WRAPPER:-$ROOT/target/debug/bnano-rust}
[ -x "$NANO" ] || { echo '[real-editor:nano][SKIP] nano unavailable'; exit 77; }
python3 -c 'import pexpect' >/dev/null 2>&1 || { echo '[real-editor:nano][SKIP] python3-pexpect unavailable'; exit 77; }
TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-real-nano.XXXXXX")
TMP=$(CDPATH= cd -- "$TMP" && pwd -P)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "[real-editor:nano][FAIL] $*" >&2; tail -n 15 "$TMP/err" 2>/dev/null || true; exit 1; }
mkdir -p "$TMP/work" "$TMP/store" "$TMP/home"; printf 'before\n' >"$TMP/work/a.txt"; cp "$TMP/work/a.txt" "$TMP/a.before"
ROOT_ENV="$ROOT" TMP_ENV="$TMP" NANO_ENV="$NANO" WRAPPER_ENV="$WRAPPER" timeout --foreground --signal=TERM --kill-after=2 20 python3 - <<'PY' 2>"$TMP/err"
import os, pexpect, signal, time
signal.alarm(17)
r,t,n,w=os.environ['ROOT_ENV'],os.environ['TMP_ENV'],os.environ['NANO_ENV'],os.environ['WRAPPER_ENV']
env=os.environ.copy(); env.update(HOME=t+'/home',BEDIT_HOME=t+'/store',BEDIT_EDITOR=n,BEDIT_POLL_SECS='0.01',BEDIT_SPLASH_MS='0')
c=pexpect.spawn(w,['-I','-F','--nohelp','a.txt'],cwd=t+'/work',env=env,encoding='utf-8',timeout=8)
c.expect('GNU nano'); c.sendcontrol('k'); c.send('nano save one'); c.sendcontrol('o'); c.send('\r'); time.sleep(.2)
c.sendcontrol('k'); c.send('nano save two'); c.sendcontrol('o'); c.send('\r'); time.sleep(.2); c.sendcontrol('x'); c.expect(pexpect.EOF); c.close()
if c.exitstatus != 0: raise SystemExit(f'nano exit {c.exitstatus}')
PY
count=$(find "$TMP/store/access" -type f -name '*::_::a.txt::_::*::_::a' | wc -l)
[ "$count" -eq 2 ] || fail "a revisions=$count, expected 2"
cmp "$TMP/a.before" "$(find "$TMP/store/backups" -name '*::_::a.txt::_::1::_::b')" >/dev/null || fail 'a backup'
HOME="$TMP/home" BEDIT_HOME="$TMP/store" "$ROOT/target/debug/bedit-rust" -gbd "$TMP/work/a.txt" 2 | grep -Fx 'nano save two' >/dev/null || fail 'a render'
ROOT_ENV="$ROOT" TMP_ENV="$TMP" NANO_ENV="$NANO" WRAPPER_ENV="$WRAPPER" timeout --foreground --signal=TERM --kill-after=2 15 python3 - <<'PY' 2>>"$TMP/err"
import os, pexpect, signal
signal.alarm(12)
r,t,n,w=os.environ['ROOT_ENV'],os.environ['TMP_ENV'],os.environ['NANO_ENV'],os.environ['WRAPPER_ENV']
env=os.environ.copy(); env.update(HOME=t+'/home',BEDIT_HOME=t+'/new-store',BEDIT_EDITOR=n,BEDIT_SPLASH_MS='0')
c=pexpect.spawn(w,['-I','-F','--nohelp','new.txt'],cwd=t+'/work',env=env,encoding='utf-8',timeout=8)
c.expect('GNU nano'); c.send('new nano file'); c.sendcontrol('o'); c.send('\r'); c.sendcontrol('x'); c.expect(pexpect.EOF); c.close()
if c.exitstatus != 0: raise SystemExit(f'nano new-file exit {c.exitstatus}')
PY
[ "$(find "$TMP/new-store/access" -type f -name '*::_::new.txt::_::*::_::a' | wc -l)" -eq 1 ] || fail 'new file revision'
HOME="$TMP/home" BEDIT_HOME="$TMP/new-store" "$ROOT/target/debug/bedit-rust" -gbd "$TMP/work/new.txt" 1 | grep -Fx 'new nano file' >/dev/null || fail 'new file render'
pgrep -f "$TMP.*nano" >/dev/null 2>&1 && fail 'stale process'
echo '[real-editor:nano][PASS] explicit and repeated human-key saves; read-file semantics covered separately'
