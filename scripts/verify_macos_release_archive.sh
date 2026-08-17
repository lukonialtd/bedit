#!/bin/sh
set -eu

[ "$#" -eq 1 ] || { echo 'usage: verify_macos_release_archive.sh ARCHIVE' >&2; exit 2; }
ARCHIVE=$1
TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-macos-release-verify.XXXXXX")
trap 'chmod -R u+w "$TMP" 2>/dev/null || true; rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "bedit macOS release verification: $*" >&2; exit 1; }
[ "$(uname -s)" = Darwin ] || fail 'native macOS host required'
case $(basename "$ARCHIVE") in
  bedit-macos-x86_64.tar.gz) expected_arch=x86_64 ;;
  bedit-macos-arm64.tar.gz) expected_arch=arm64 ;;
  *) fail 'unexpected macOS archive name' ;;
esac
top=$(basename "$ARCHIVE" .tar.gz)
mkdir "$TMP/extract" "$TMP/home" "$TMP/store"
tar -xzf "$ARCHIVE" -C "$TMP/extract"
RELEASE="$TMP/extract/$top"
[ -x "$RELEASE/install_bedit.sh" ] || fail 'installer missing'
for name in bedit bed bvi bnvim bnano bpico bemacs; do
  binary="$RELEASE/payload/$name-rust"
  [ -x "$binary" ] || fail "payload missing $name-rust"
  file "$binary" | grep -F 'Mach-O 64-bit' >/dev/null || fail "$name-rust is not Mach-O"
  file "$binary" | grep -F "$expected_arch" >/dev/null || fail "$name-rust architecture mismatch"
done
[ "$("$RELEASE/payload/bedit-rust" --version)" = 'bedit 0.1.0' ] || fail 'version mismatch'
"$RELEASE/payload/bedit-rust" --editor-registry | grep -Fx 'vi bvi' >/dev/null || fail 'registry boundary'
if HOME="$TMP/home" "$RELEASE/install_bedit.sh" --non-interactive --scope user \
  --prefix "$TMP/prefix" >"$TMP/install.out" 2>"$TMP/install.err"; then
  fail 'unsupported secure installation succeeded'
fi
grep -F 'secure installation is supported only on Linux' "$TMP/install.err" >/dev/null ||
  fail 'unsupported installation did not fail closed clearly'
[ ! -e "$TMP/prefix" ] || fail 'failed installation left a prefix'

TUI="$RELEASE/payload/bedit-rust" HOME_DIR="$TMP/home" STORE="$TMP/store" python3 - <<'PY'
import fcntl, os, pty, select, signal, struct, subprocess, termios, time
env = os.environ.copy()
env.update(HOME=os.environ['HOME_DIR'], BEDIT_HOME=os.environ['STORE'], TERM='xterm')
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', 24, 80, 0, 0))
proc = subprocess.Popen([os.environ['TUI']], stdin=slave, stdout=slave, stderr=slave,
                        env=env, start_new_session=True, close_fds=True)
os.close(slave); seen = b''; deadline = time.monotonic() + 12
try:
    while time.monotonic() < deadline and proc.poll() is None:
        ready, _, _ = select.select([master], [], [], 0.1)
        if ready:
            try: seen += os.read(master, 65536)
            except OSError: break
        if b'Bedit' in seen:
            os.write(master, b'q'); break
    if proc.poll() is None: os.killpg(proc.pid, signal.SIGKILL)
    rc = proc.wait(timeout=2)
finally:
    os.close(master)
if rc != 0 or b'Bedit' not in seen:
    raise SystemExit(f'read-only TUI boundary failed: rc={rc}')
PY
if pgrep -f "$TMP" >/dev/null 2>&1; then fail 'stale verification process'; fi
echo "verified read-only/fail-closed $(basename "$ARCHIVE")"
