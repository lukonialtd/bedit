#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
NVIM=${BEDIT_REAL_NVIM:-$(command -v nvim 2>/dev/null || true)}
[ -x "$NVIM" ] || { echo '[real-editor:nvim][SKIP] nvim unavailable'; exit 77; }
TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-real-nvim.XXXXXX")
TMP=$(CDPATH= cd -- "$TMP" && pwd -P)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "[real-editor:nvim][FAIL] $*" >&2; tail -n 15 "$TMP/err" 2>/dev/null || true; exit 1; }
count() { find "$TMP/store/access" -type f -name "*::_::$1::_::*::_::a" | wc -l; }
mkdir -p "$TMP/work" "$TMP/store" "$TMP/home/.config/nvim"
for file in a b c; do printf '%s before\n' "$file" >"$TMP/work/$file.txt"; cp "$TMP/work/$file.txt" "$TMP/$file.before"; done
cat >"$TMP/session.vim" <<'EOF'
set nomore
call setline(1, 'a save one')
write
sleep 120m
split b.txt
sleep 120m
call setline(1, 'b saved')
write
sleep 120m
vsplit c.txt
sleep 120m
call setline(1, 'c saved')
write
sleep 120m
buffer a.txt
call setline(1, 'a save two')
write
sleep 120m
quitall
EOF
(cd "$TMP/work" && HOME="$TMP/home" BEDIT_HOME="$TMP/store" BEDIT_POLL_SECS=0.01 \
 timeout --foreground --signal=TERM --kill-after=2 20 "$ROOT/target/debug/bnvim-rust" \
 --headless -u NONE -i NONE -n a.txt -S "$TMP/session.vim") >"$TMP/out" 2>"$TMP/err" || fail 'editor journey failed'
[ "$(count a.txt)" -eq 2 ] || fail "a.txt revisions=$(count a.txt), expected 2"
[ "$(count b.txt)" -eq 1 ] || fail "b.txt revisions=$(count b.txt), expected 1"
[ "$(count c.txt)" -eq 1 ] || fail "c.txt revisions=$(count c.txt), expected 1"
cmp "$TMP/a.before" "$(find "$TMP/store/backups" -name '*::_::a.txt::_::1::_::b')" >/dev/null || fail 'a backup'
for pair in 'a:a save two' 'b:b saved' 'c:c saved'; do
 file=${pair%%:*}; expected=${pair#*:}
 HOME="$TMP/home" BEDIT_HOME="$TMP/store" "$ROOT/target/debug/bedit-rust" -gbd "$TMP/work/$file.txt" "$(count "$file.txt")" \
  | grep -Fx "$expected" >/dev/null || fail "$file render"
done
HOME="$TMP/home" BEDIT_HOME="$TMP/store" "$ROOT/target/debug/bedit-rust" -gd "$TMP/work/b.txt" 1 \
 | grep -F '+b saved' >/dev/null || fail 'b diff'
find "$TMP/store/access" -type f | grep -E '(init\.lua|\.sw[p-z]|~)' >/dev/null && fail 'runtime/temp pollution'
pgrep -f "$TMP.*nvim" >/dev/null 2>&1 && fail 'stale process'
echo '[real-editor:nvim][PASS] save, split, vsplit, dynamic files, revisit'
