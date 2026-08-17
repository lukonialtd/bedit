#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
BIN="$ROOT/target/debug/bedit-rust"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-stage9-1.XXXXXX")
trap 'chmod -R u+w "$TMP" 2>/dev/null || true; rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "[stage9.1][FAIL] $*" >&2; exit 1; }

cargo test --quiet --lib 'tui::tests' --manifest-path "$ROOT/Cargo.toml"

command -v python3 >/dev/null || fail 'python3 required for bounded PTY boundary'
python3 -c 'import pexpect' >/dev/null 2>&1 || fail 'pexpect required for bounded PTY boundary'
mkdir -p "$TMP/work" "$TMP/store" "$TMP/home"
printf 'one\n' >"$TMP/work/demo.txt"
cat >"$TMP/editor" <<'EOF'
#!/bin/sh
printf '%s\n' "$NEXT_CONTENT" >"$TARGET"
EOF
chmod 755 "$TMP/editor"
for content in two three; do
  HOME="$TMP/home" BEDIT_HOME="$TMP/store" BEDIT_EDITOR="$TMP/editor" \
    NEXT_CONTENT="$content" TARGET="$TMP/work/demo.txt" \
    "$ROOT/target/debug/bed-rust" "$TMP/work/demo.txt" >/dev/null 2>/dev/null
done

ROOT_ENV="$ROOT" BASE_ENV="$TMP" timeout --foreground --signal=TERM --kill-after=2 15 python3 - <<'PY'
import os, pexpect, signal, time
signal.alarm(12)
root, base = os.environ['ROOT_ENV'], os.environ['BASE_ENV']
env = os.environ.copy()
env.update(HOME=base + '/home', BEDIT_HOME=base + '/store', TERM='xterm-256color')
child = pexpect.spawn(root + '/target/debug/bedit-rust', cwd=base + '/work', env=env,
                     dimensions=(24, 90), encoding='utf-8', timeout=5)
log = open(base + '/typescript', 'w', encoding='utf-8')
child.logfile_read = log
child.expect('TIMELINE')
child.send('\t')                 # Repos/Files tab
child.expect('HISTORY')
child.send('\x1b[C')             # history panel
child.send('d')                   # mark newest
child.send('\x1b[Bd')            # compare with prior revision
child.send('n')                   # next diff hunk
child.send('/')
child.send('three')               # incremental rendered-history search
child.expect('SEARCH')
child.send('\r')                  # explicitly inspect matching revision
child.expect('Actor:')
child.send('\x1b')                # back to search results
child.send('\x1b')                # main
child.send('H')
child.expect('TIMELINE')
child.send('\r')                  # inspect selected timeline event
child.expect('Actor:')
child.send('\x1b')
child.send('?')
child.expect('diff hunks')
child.send('\x1b')
time.sleep(.15)
child.send('q')
child.expect(pexpect.EOF)
child.close(); log.close()
if child.exitstatus != 0: raise SystemExit(f'TUI exited {child.exitstatus}')
PY

grep -F 'SEARCH' "$TMP/typescript" >/dev/null || fail 'search was not exercised'
grep -F 'TIMELINE' "$TMP/typescript" >/dev/null || fail 'timeline was not exercised'
grep -F 'Actor:' "$TMP/typescript" >/dev/null || fail 'inspection metadata was not exercised'
if pgrep -f "target/debug/bedit-rust.*$TMP" >/dev/null 2>&1; then
  fail 'TUI process survived bounded boundary'
fi

echo '[stage9.1] TUI history/search/navigation polish complete'
