#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
BVI="$ROOT/target/debug/bvi-rust"
BED="$ROOT/target/debug/bed-rust"
CLI="$ROOT/target/debug/bedit-rust"
VIM=${BEDIT_TEST_VIM:-/usr/bin/vim}
[ -x "$VIM" ] || { echo '[stage8b][FAIL] real Vim is required' >&2; exit 1; }
TMP=$(mktemp -d /tmp/bedit-stage8b.XXXXXX)
trap 'chmod -R u+w "$TMP" 2>/dev/null || true; rm -rf "$TMP"' EXIT HUP INT TERM

fail() { echo "[stage8b][FAIL] $1" >&2; exit 1; }
revision_count() { find "$1/access" -type f -name "*::_::$2::_::*::_::a" | wc -l; }

BASE="$TMP/real-vim"; STORE="$BASE/store"; WORK="$BASE/work"
mkdir -p "$STORE" "$WORK" "$BASE/home/.vim/plugin"
printf 'explicit unchanged\n' > "$WORK/a.txt"
dd if=/dev/zero bs=1048576 count=8 2>/dev/null | tr '\000' x > "$WORK/b.txt"
printf '\n' >> "$WORK/b.txt"
cp "$WORK/b.txt" "$BASE/original-b.txt"
cat > "$BASE/session.vim" <<'EOF'
set nomore
edit b.txt
let deadline = reltimefloat(reltime()) + 10.0
let expected = expand('%:p')
while reltimefloat(reltime()) < deadline
  if filereadable($BEDIT_DISCOVERY_MARKER)
        \ && index(readfile($BEDIT_DISCOVERY_MARKER), expected) >= 0
    break
  endif
  sleep 10m
endwhile
if !filereadable($BEDIT_DISCOVERY_MARKER)
      \ || index(readfile($BEDIT_DISCOVERY_MARKER), expected) < 0
  cquit 90
endif
silent %delete _
call setline(1, ['dynamic vim save', 'rendered state'])
write
sleep 100m
quitall
EOF

set +e
(cd "$WORK" && HOME="$BASE/home" BEDIT_HOME="$STORE" BEDIT_EDITOR="$VIM" BEDIT_POLL_SECS=0.005 BEDIT_DISCOVERY_SECS=0.001 \
  BEDIT_DISCOVERY_MARKER="$BASE/discovered" BEDIT_SESSION_TRACE="$BASE/trace" \
  "$BVI" -N -u NONE -i NONE -n -es a.txt -S "$BASE/session.vim") >"$BASE/vim.out" 2>"$BASE/vim.err"
vim_rc=$?
set -e
[ "$vim_rc" -eq 0 ] || fail "real Vim wrapper exited $vim_rc"
if [ "$(revision_count "$STORE" b.txt)" -ne 1 ]; then
  find "$STORE" -type f -print >&2 || true
  [ ! -f "$BASE/trace" ] || sed -n '1,80p' "$BASE/trace" >&2
  fail 'b.txt did not produce exactly one revision'
fi
[ "$(revision_count "$STORE" a.txt)" -eq 0 ] || fail 'explicit unchanged a.txt created a bogus revision'
if [ "$(find "$STORE/access" -type f | wc -l)" -ne 1 ]; then
  find "$STORE/access" -type f >&2
  fail 'an unrelated file entered the repository'
fi
backup=$(find "$STORE/backups" -type f -name '*::_::b.txt::_::1::_::b')
cmp "$BASE/original-b.txt" "$backup" || fail 'b.txt was not baselined before its edit'
HOME="$BASE/home" BEDIT_HOME="$STORE" "$CLI" -gbd "$WORK/b.txt" 1 > "$BASE/rust-rendered"
tail -n 2 "$BASE/rust-rendered" | grep -Fx 'dynamic vim save' >/dev/null || fail 'Rust did not render discovered revision'
tail -n 1 "$BASE/rust-rendered" | grep -Fx 'rendered state' >/dev/null || fail 'Rust rendered wrong discovered content'
if find "$STORE/access" -type f | grep -E '(vimrc|syntax\.vim|synload\.vim|syncolor\.vim|filetype\.vim|netrwPlugin\.vim|\.sw[p-z]|~)' >/dev/null; then
  fail 'Vim runtime/config/temp file entered the repository'
fi

# Seeing a legitimate descriptor only establishes a baseline; it is not a save.
BASE="$TMP/no-save"; STORE="$BASE/store"; WORK="$BASE/work"
mkdir -p "$STORE" "$WORK"
printf 'explicit\n' > "$WORK/a.txt"
printf 'discovered unchanged\n' > "$WORK/b.txt"
cat > "$BASE/holder" <<'EOF'
#!/bin/sh
exec 9<"$DYNAMIC_TARGET"
sleep 0.15
EOF
chmod 755 "$BASE/holder"
(cd "$WORK" && HOME="$BASE" BEDIT_HOME="$STORE" BEDIT_EDITOR="$BASE/holder" DYNAMIC_TARGET="$WORK/b.txt" BEDIT_DISCOVERY_SECS=0.005 "$BVI" a.txt) > "$BASE/out" 2> "$BASE/err"
[ "$(revision_count "$STORE" b.txt)" -eq 0 ] || fail 'discovery alone created a revision'

# A discovered new file joins the normal watcher, and its last change is flushed.
BASE="$TMP/final-flush"; STORE="$BASE/store"; WORK="$BASE/work"
mkdir -p "$STORE" "$WORK"
printf 'explicit\n' > "$WORK/a.txt"
cat > "$BASE/creator" <<'EOF'
#!/bin/sh
sleep 0.05
: > "$DYNAMIC_TARGET"
exec 9<"$DYNAMIC_TARGET"
sleep 0.15
printf 'new file final state\n' > "$DYNAMIC_TARGET"
EOF
chmod 755 "$BASE/creator"
(cd "$WORK" && HOME="$BASE" BEDIT_HOME="$STORE" BEDIT_EDITOR="$BASE/creator" DYNAMIC_TARGET="$WORK/new.txt" \
  BEDIT_POLL_SECS=1 BEDIT_DISCOVERY_SECS=0.005 "$BVI" a.txt) > "$BASE/out" 2> "$BASE/err"
[ "$(revision_count "$STORE" new.txt)" -eq 1 ] || fail 'final flush missed discovered new file'
HOME="$BASE" BEDIT_HOME="$STORE" "$CLI" -gbd "$WORK/new.txt" 1 | tail -n 1 | grep -Fx 'new file final state' >/dev/null || fail 'new-file final flush rendered incorrectly'

# A child that disappears around an FD scan still gets explicit final-flush safety.
BASE="$TMP/proc-race"; STORE="$BASE/store"; WORK="$BASE/work"
mkdir -p "$STORE" "$WORK"
printf 'before\n' > "$WORK/a.txt"
cat > "$BASE/quick-editor" <<'EOF'
#!/bin/sh
printf 'after proc race\n' > "$EXPLICIT_TARGET"
EOF
chmod 755 "$BASE/quick-editor"
(cd "$WORK" && HOME="$BASE" BEDIT_HOME="$STORE" BEDIT_EDITOR="$BASE/quick-editor" EXPLICIT_TARGET="$WORK/a.txt" \
  BEDIT_DISCOVERY_SECS=0.001 "$BVI" a.txt) > "$BASE/out" 2> "$BASE/err"
[ "$(revision_count "$STORE" a.txt)" -eq 1 ] || fail 'FD observation race broke explicit tracking'

# The same descriptor activity is deliberately ignored by non-bvi wrappers.
BASE="$TMP/bed-scope"; STORE="$BASE/store"; WORK="$BASE/work"
mkdir -p "$STORE" "$WORK"
printf 'explicit\n' > "$WORK/a.txt"
printf 'before\n' > "$WORK/b.txt"
cat > "$BASE/writer" <<'EOF'
#!/bin/sh
exec 9<"$DYNAMIC_TARGET"
sleep 0.1
printf 'bed must ignore this\n' > "$DYNAMIC_TARGET"
sleep 0.1
EOF
chmod 755 "$BASE/writer"
(cd "$WORK" && HOME="$BASE" BEDIT_HOME="$STORE" BEDIT_EDITOR="$BASE/writer" DYNAMIC_TARGET="$WORK/b.txt" \
  BEDIT_POLL_SECS=0.01 BEDIT_DISCOVERY_SECS=0.001 "$BED" a.txt) > "$BASE/out" 2> "$BASE/err"
[ "$(revision_count "$STORE" b.txt)" -eq 0 ] || fail 'dynamic discovery leaked into bed'

echo '[stage8b] dynamic bvi complete'
