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
  cat >"$BASE/session.vim" <<'EOF'
set nomore
let g:store = $BEDIT_TEST_STORE
let g:marker = $BEDIT_TEST_DISCOVERY_MARKER
let g:trace = $BEDIT_SESSION_TRACE
function! WaitForDiscovery(path)
  let deadline = reltimefloat(reltime()) + 10.0
  let expected = fnamemodify(a:path, ':p')
  while reltimefloat(reltime()) < deadline
    if filereadable(g:marker) && index(readfile(g:marker), expected) >= 0 | return | endif
    sleep 10m
  endwhile
  cquit 90
endfunction
function! WaitForPublication(expected)
  let deadline = reltimefloat(reltime()) + 10.0
  while reltimefloat(reltime()) < deadline
    let publications = 0
    if filereadable(g:trace)
      for line in readfile(g:trace)
        if stridx(line, ' event=publish-complete ') >= 0
          let publications += 1
        endif
      endfor
    endif
    if publications == a:expected | return | endif
    if publications > a:expected | cquit 91 | endif
    sleep 10m
  endwhile
  call writefile([
        \ 'trace=' . g:trace,
        \ 'readable=' . filereadable(g:trace),
        \ 'lines=' . string(filereadable(g:trace) ? readfile(g:trace) : [])
        \ ], $BEDIT_TEST_VIM_DIAGNOSTIC)
  cquit 92
endfunction
" Let the already-started wrapper enter its polling loop before this
" non-interactive script performs the first write and begins waiting on it.
sleep 500m
call setline(1, 'a save one')
write
call WaitForPublication(1)
split b.txt
call WaitForDiscovery(expand('%:p'))
call setline(1, 'b saved')
write
call WaitForPublication(2)
vsplit c.txt
call WaitForDiscovery(expand('%:p'))
call setline(1, 'c saved')
write
call WaitForPublication(3)
buffer a.txt
call setline(1, 'a save two')
write
call WaitForPublication(4)
quitall
EOF
  (cd "$WORK" && HOME="$BASE/home" BEDIT_HOME="$STORE" BEDIT_EDITOR="$VIM" \
    BEDIT_TESTING=1 \
    BEDIT_POLL_SECS=0.01 BEDIT_DISCOVERY_SECS=0.01 \
    BEDIT_DISCOVERY_MARKER="$BASE/discovered" BEDIT_TEST_STORE="$STORE" \
    BEDIT_TEST_DISCOVERY_MARKER="$BASE/discovered" BEDIT_SESSION_TRACE="$BASE/trace" \
    BEDIT_TEST_VIM_DIAGNOSTIC="$BASE/vim-diagnostic" \
    timeout --foreground --signal=TERM --kill-after=2 25 "$ROOT/target/debug/bvi-rust" \
    -N -u NONE -i NONE -n -es a.txt -S "$BASE/session.vim") >"$BASE/out" 2>"$BASE/err" || {
      sed -n '1,120p' "$BASE/err" >&2
      [ ! -f "$BASE/discovered" ] || { echo 'discovered:' >&2; sed -n '1,40p' "$BASE/discovered" >&2; }
      echo 'access records:' >&2
      find "$STORE/access" -type f -print 2>/dev/null >&2 || true
      find "$BASE" -maxdepth 4 -type f -print >&2 || true
      [ ! -f "$BASE/trace" ] || { echo 'session trace:' >&2; sed -n '1,80p' "$BASE/trace" >&2; }
      [ ! -f "$BASE/vim-diagnostic" ] || { echo 'Vim diagnostic:' >&2; sed -n '1,20p' "$BASE/vim-diagnostic" >&2; }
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
