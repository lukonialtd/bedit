#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
fail() { echo "[stage8e][FAIL] $1" >&2; exit 1; }
TMP=$(mktemp -d /tmp/bedit-stage8e.XXXXXX)
trap 'chmod -R u+w "$TMP" 2>/dev/null || true; rm -rf "$TMP"' EXIT HUP INT TERM

for name in bedit bed bvi bnvim bnano bpico bemacs; do
  [ -x "$ROOT/bin/$name" ] || fail "missing Rust product launcher $name"
done

for name in bedit bed bvi bnano bpico bemacs; do
  [ ! -e "$ROOT/bin/$name-perl" ] || fail "active Perl launcher remains: $name-perl"
done

[ -f "$ROOT/src/bin/bnvim-rust.rs" ] || fail 'missing shared Rust bnvim binary'
! grep -F -- '--implementation' "$ROOT/install_bedit.sh" >/dev/null ||
  fail 'installer still exposes implementation migration logic'
if rg -n 'bin/[^" ]*perl|Command::new\([^)]*perl|exec perl|^#!.*perl|--implementation[ =]+perl' \
  "$ROOT/src" "$ROOT/bin" "$ROOT/install_bedit.sh" "$ROOT/tests" \
  --glob '*.rs' --glob '*.sh' --glob '!stage8e_rust_only_editor_coverage.sh' >/dev/null; then
  fail 'active runtime or test Perl dependency remains'
fi

# Rust-only installation is idempotent, removes stale migration routes, and
# preserves the replaced external binary before an update.
mkdir -p "$TMP/fake" "$TMP/prefix/bin" "$TMP/prefix/libexec/bedit"
for name in bedit bed bvi bnvim bnano bpico bemacs; do
  printf '#!/bin/sh\nprintf "new:%s\\n"\n' "$name" > "$TMP/fake/$name-rust"
  chmod 755 "$TMP/fake/$name-rust"
done
printf '#!/bin/sh\nprintf "new:bedit-ide\n"\n' > "$TMP/fake/bedit-ide"; chmod 755 "$TMP/fake/bedit-ide"
printf '#!/bin/sh\nprintf old\\n\n' > "$TMP/prefix/libexec/bedit/bedit-rust"
chmod 755 "$TMP/prefix/libexec/bedit/bedit-rust"
printf stale > "$TMP/prefix/libexec/bedit/bedit-perl"
ln -s ../libexec/bedit/bedit-perl "$TMP/prefix/bin/bedit-perl"
BEDIT_CONFIG_DIR="$TMP/etc/bedit" BEDIT_RUST_BIN_DIR="$TMP/fake" "$ROOT/install_bedit.sh" --prefix "$TMP/prefix"
BEDIT_CONFIG_DIR="$TMP/etc/bedit" BEDIT_RUST_BIN_DIR="$TMP/fake" "$ROOT/install_bedit.sh" --prefix "$TMP/prefix"
grep -F 'printf old' "$TMP/prefix/libexec/bedit/bedit-rust.previous" >/dev/null || fail 'replaced binary backup missing'
[ ! -e "$TMP/prefix/bin/bedit-perl" ] && [ ! -e "$TMP/prefix/libexec/bedit/bedit-perl" ] || fail 'stale Perl install route remains'

# Neovim routing/argv/streams/exit and explicit final flush are covered with a
# deterministic editor boundary even when the real package is unavailable.
cat > "$TMP/fake-nvim" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "$NVIM_ARGV"
printf 'nvim stdout\n'
printf 'nvim stderr\n' >&2
printf 'nvim saved\n' > "$NVIM_TARGET"
exit 9
EOF
chmod 755 "$TMP/fake-nvim"
mkdir -p "$TMP/nvim/store" "$TMP/nvim/work"
printf 'before\n' > "$TMP/nvim/work/a.txt"
set +e
(cd "$TMP/nvim/work" && HOME="$TMP/nvim" BEDIT_HOME="$TMP/nvim/store" BEDIT_EDITOR="$TMP/fake-nvim" NVIM_ARGV="$TMP/nvim/argv" NVIM_TARGET="$TMP/nvim/work/a.txt" "$ROOT/target/debug/bnvim-rust" --clean a.txt) >"$TMP/nvim/out" 2>"$TMP/nvim/err"
nvim_rc=$?
set -e
[ "$nvim_rc" -eq 9 ] || fail 'bnvim exit status'
printf '%s\n' --clean a.txt > "$TMP/nvim/expected"; cmp "$TMP/nvim/expected" "$TMP/nvim/argv" || fail 'bnvim argv'
grep -Fx 'nvim stdout' "$TMP/nvim/out" >/dev/null || fail 'bnvim stdout'
grep -Fx 'nvim stderr' "$TMP/nvim/err" >/dev/null || fail 'bnvim stderr'
grep -F 'a.txt: 1 revision captured' "$TMP/nvim/out" >/dev/null || fail 'bnvim final flush'
! grep "$(printf '\033')" "$TMP/nvim/out" >/dev/null || fail 'bnvim non-TTY ANSI'

# BusyBox vi is selected only through an isolated PATH; the system vi is never
# modified. The real PTY boundary is bounded by both Python and timeout.
if command -v busybox >/dev/null && busybox --list | grep -Fx vi >/dev/null; then
  command -v python3 >/dev/null || fail 'python3 required for BusyBox vi boundary'
  python3 -c 'import pexpect' >/dev/null 2>&1 || fail 'pexpect required for BusyBox vi boundary'
  mkdir -p "$TMP/busybox/path" "$TMP/busybox/store" "$TMP/busybox/work"
  ln -s "$(command -v busybox)" "$TMP/busybox/path/vi"
  printf 'before\n' > "$TMP/busybox/work/a.txt"
  ROOT_ENV="$ROOT" BASE_ENV="$TMP/busybox" timeout --foreground --signal=TERM --kill-after=2 15 python3 - <<'PY'
import os, pexpect, signal, time
signal.alarm(12)
root, base = os.environ['ROOT_ENV'], os.environ['BASE_ENV']
env = os.environ.copy()
env.pop('BEDIT_EDITOR', None); env.pop('EDITOR', None)
env.update(PATH=base + '/path:/usr/bin:/bin', HOME=base, BEDIT_HOME=base + '/store', BEDIT_SPLASH_MS='0')
child = pexpect.spawn(root + '/target/debug/bvi-rust', ['a.txt'], cwd=base + '/work', env=env, encoding='utf-8', timeout=8)
time.sleep(.3); child.send('ggcc'); time.sleep(.2); child.send('busybox save'); time.sleep(.2)
child.send('\x1b'); time.sleep(.2); child.send(':wq\r'); child.expect(pexpect.EOF); child.close()
if child.exitstatus != 0: raise SystemExit(f'BusyBox vi exit {child.exitstatus}')
PY
  grep -Fx 'busybox save' "$TMP/busybox/work/a.txt" >/dev/null || fail 'BusyBox vi save'
  [ "$(find "$TMP/busybox/store/access" -type f | wc -l)" -eq 1 ] || fail 'BusyBox vi tracked unrelated files'
  HOME="$TMP/busybox" BEDIT_HOME="$TMP/busybox/store" "$ROOT/target/debug/bedit-rust" -gbd "$TMP/busybox/work/a.txt" 1 | grep -Fx 'busybox save' >/dev/null || fail 'BusyBox vi render'
  set +e
  "$TMP/busybox/path/vi" -H >"$TMP/busybox/direct.out" 2>/dev/null
  direct_rc=$?
  (cd "$TMP/busybox/work" && env -u BEDIT_EDITOR -u EDITOR PATH="$TMP/busybox/path:/usr/bin:/bin" HOME="$TMP/busybox" BEDIT_HOME="$TMP/busybox/non-tty-store" "$ROOT/target/debug/bvi-rust" -H) >"$TMP/busybox/wrapped.out" 2>/dev/null
  wrapped_rc=$?
  set -e
  [ "$wrapped_rc" -eq "$direct_rc" ] || fail 'BusyBox vi non-TTY exit status'
  cmp "$TMP/busybox/direct.out" "$TMP/busybox/wrapped.out" || fail 'BusyBox vi argv/stdout passthrough'
  ! grep -i 'edits backed up by Bedit' "$TMP/busybox/wrapped.out" >/dev/null || fail 'BusyBox vi non-TTY splash'
  ! grep "$(printf '\033')" "$TMP/busybox/wrapped.out" >/dev/null || fail 'BusyBox vi non-TTY ANSI'
  echo '[stage8e] real BusyBox vi compatibility complete'
else
  echo '[stage8e][SKIP] BusyBox vi unavailable (Debian/Ubuntu: sudo apt-get install busybox)' >&2
fi

if command -v nvim >/dev/null; then
  mkdir -p "$TMP/real-nvim/store" "$TMP/real-nvim/work" "$TMP/real-nvim/home/.config/nvim"
  printf 'explicit unchanged\n' > "$TMP/real-nvim/work/a.txt"
  awk 'BEGIN { for (i=0; i<65536; i++) print "0123456789abcdef" }' > "$TMP/real-nvim/work/b.txt"
  cp "$TMP/real-nvim/work/b.txt" "$TMP/real-nvim/original"
  cat > "$TMP/real-nvim/session.vim" <<EOF
set nomore
edit b.txt
let deadline = reltimefloat(reltime()) + 10.0
while !filereadable('$TMP/real-nvim/discovered') && reltimefloat(reltime()) < deadline
  edit! b.txt
  sleep 20m
endwhile
if !filereadable('$TMP/real-nvim/discovered') | cquit 90 | endif
normal! ggccdynamic neovim save
write
quitall
EOF
  (cd "$TMP/real-nvim/work" && HOME="$TMP/real-nvim/home" BEDIT_HOME="$TMP/real-nvim/store" \
    BEDIT_DISCOVERY_SECS=0.001 BEDIT_DISCOVERY_MARKER="$TMP/real-nvim/discovered" \
    BEDIT_DISCOVERY_EXPECT="$TMP/real-nvim/work/b.txt" \
    timeout --foreground --signal=TERM --kill-after=2 20 "$ROOT/target/debug/bnvim-rust" \
    --headless -u NONE -i NONE -n a.txt -S "$TMP/real-nvim/session.vim") >"$TMP/real-nvim/out" 2>"$TMP/real-nvim/err"
  [ "$(find "$TMP/real-nvim/store/access" -type f -name '*::_::b.txt::_::*::_::a' | wc -l)" -eq 1 ] || fail 'real Neovim revision count'
  [ "$(find "$TMP/real-nvim/store/access" -type f | wc -l)" -eq 1 ] || fail 'real Neovim unrelated tracking'
  backup=$(find "$TMP/real-nvim/store/backups" -type f -name '*::_::b.txt::_::1::_::b')
  cmp "$TMP/real-nvim/original" "$backup" || fail 'real Neovim baseline'
  HOME="$TMP/real-nvim/home" BEDIT_HOME="$TMP/real-nvim/store" "$ROOT/target/debug/bedit-rust" -gbd "$TMP/real-nvim/work/b.txt" 1 | grep -Fx 'dynamic neovim save' >/dev/null || fail 'real Neovim render'
  if pgrep -f 'bnvim-rust|nvim --headless' >/dev/null 2>&1; then fail 'stale Neovim process'; fi
  echo '[stage8e] real Neovim dynamic discovery complete'
else
  echo '[stage8e][SKIP] real Neovim unavailable (Debian/Ubuntu: sudo apt-get install neovim)' >&2
fi

echo '[stage8e] Rust-only editor coverage complete'
