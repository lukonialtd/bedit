#!/bin/sh
set -eu

[ "$#" -eq 1 ] || { echo 'usage: verify_release_archive.sh ARCHIVE' >&2; exit 2; }
ARCHIVE=$1
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-release-verify.XXXXXX")
trap 'chmod -R u+w "$TMP" 2>/dev/null || true; rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "bedit release verification: $*" >&2; exit 1; }

[ -f "$ARCHIVE" ] || fail "archive not found: $ARCHIVE"
case $(basename "$ARCHIVE") in
  bedit-*.tar.gz) top=$(basename "$ARCHIVE" .tar.gz) ;;
  *) fail 'unexpected archive name' ;;
esac
mkdir "$TMP/extract" "$TMP/home" "$TMP/store" "$TMP/work"
tar -xzf "$ARCHIVE" -C "$TMP/extract"
RELEASE="$TMP/extract/$top"
[ -x "$RELEASE/install_bedit.sh" ] || fail 'installer missing or not executable'
for name in bedit bed bvi bnvim bnano bpico bemacs bedit-ide; do
  payload=$name-rust; [ "$name" != bedit-ide ] || payload=bedit-ide
  [ -x "$RELEASE/payload/$payload" ] || fail "payload missing $payload"
done

PREFIX="$TMP/prefix"
HOME="$TMP/home" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
  "$RELEASE/install_bedit.sh" --non-interactive --scope user --prefix "$PREFIX" >/dev/null
version=$(sed -n 's/^version = "\([^"]*\)"/\1/p' "$ROOT/Cargo.toml" | head -1)
[ "$("$PREFIX/bin/bedit" --version)" = "bedit $version" ] || fail 'installed version mismatch'
for name in bedit bed bvi bnvim bnano bpico bemacs bedit-ide; do [ -x "$PREFIX/bin/$name" ] || fail "named command missing: $name"; done

# Exercise the real TUI in a bounded PTY using only Python's standard library.
TUI="$PREFIX/bin/bedit" HOME_DIR="$TMP/home" STORE="$TMP/store" python3 - <<'PY'
import fcntl, os, pty, re, select, signal, struct, subprocess, termios, time
env = os.environ.copy()
env.update(HOME=os.environ['HOME_DIR'], BEDIT_HOME=os.environ['STORE'], TERM='xterm')
master, slave = pty.openpty()
# The minimum supported layout renders the product marker as literal text,
# allowing an exact assertion after terminal control sequences are removed.
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', 12, 42, 0, 0))
proc = subprocess.Popen([os.environ['TUI']], stdin=slave, stdout=slave, stderr=slave,
                        env=env, start_new_session=True, close_fds=True)
os.close(slave)
deadline = time.monotonic() + 12
seen = b''
quit_sent = False
ansi = re.compile(rb'\x1b\[[0-?]*[ -/]*[@-~]')
def rendered_marker():
    return b'BEDIT' in ansi.sub(b'', seen)
try:
    while time.monotonic() < deadline and proc.poll() is None:
        ready, _, _ = select.select([master], [], [], 0.1)
        if ready:
            try: seen += os.read(master, 65536)
            except OSError: break
        if rendered_marker() and not quit_sent:
            time.sleep(0.2)
            os.write(master, b'q')
            quit_sent = True
    if proc.poll() is None:
        os.killpg(proc.pid, signal.SIGKILL)
    rc = proc.wait(timeout=2)
finally:
    os.close(master)
if rc != 0 or not rendered_marker():
    raise SystemExit(f'bounded TUI verification failed: rc={rc}')
PY

# `ed` provides a deterministic native editor/save boundary on both Linux and macOS.
if command -v ed >/dev/null 2>&1; then
  printf 'before\n' >"$TMP/work/release.txt"
  (cd "$TMP/work" && printf 'c\nrelease archive save\n.\nw\nq\n' | \
    HOME="$TMP/home" BEDIT_HOME="$TMP/store" BEDIT_EDITOR="$(command -v ed)" \
    "$PREFIX/bin/bed" release.txt >/dev/null)
  find "$TMP/store/access" -type f -name '*::_::release.txt::_::*::_::a' | grep . >/dev/null ||
    fail 'real ed save did not create a revision'
fi

HOME="$TMP/home" "$RELEASE/install_bedit.sh" --non-interactive --scope user \
  --prefix "$PREFIX" --uninstall >/dev/null
for name in bedit bed bvi bnvim bnano bpico bemacs bedit-ide; do
  [ ! -e "$PREFIX/bin/$name" ] || fail "uninstall left named command: $name"
done
[ ! -e "$PREFIX/libexec/bedit" ] || fail 'uninstall left support payload'
[ -d "$TMP/store" ] || fail 'uninstall removed history'
if pgrep -f "$PREFIX" >/dev/null 2>&1; then fail 'stale release verification process remains'; fi
echo "verified $(basename "$ARCHIVE")"
