#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
VIM=${BEDIT_REAL_VIM:-/usr/bin/vim}
[ -x "$VIM" ] || { echo '[real-vim-dynamic][SKIP] Vim unavailable'; exit 77; }
TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-real-vim-dynamic.XXXXXX")
trap 'chmod -R u+w "$TMP" 2>/dev/null || true; rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "[real-vim-dynamic][FAIL] $*" >&2; exit 1; }
count() { find "$1/access" -type f -name "*::_::$2::_::*::_::a" | wc -l; }

BASE="$TMP/core"; WORK="$BASE/work"; STORE="$BASE/store"
mkdir -p "$WORK" "$STORE" "$BASE/home"
printf 'a before\n' >"$WORK/a.txt"
printf 'b before\n' >"$WORK/b.txt"
cp "$WORK/b.txt" "$BASE/b.before"
cat >"$BASE/session.vim" <<'EOF'
set nomore
edit b.txt
sleep 250m
call setline(1, 'b after')
write
sleep 100m
quitall
EOF
(cd "$WORK" && HOME="$BASE/home" BEDIT_HOME="$STORE" BEDIT_EDITOR="$VIM" \
  BEDIT_POLL_SECS=0.01 BEDIT_DISCOVERY_SECS=0.005 \
  "$ROOT/target/debug/bvi-rust" -N -u NONE -i NONE -n -es a.txt -S "$BASE/session.vim") \
  >"$BASE/out" 2>"$BASE/err"
[ "$(count "$STORE" a.txt)" -eq 0 ] || fail 'unchanged a.txt produced a revision'
[ "$(count "$STORE" b.txt)" -eq 1 ] || fail 'small :e b.txt was not captured exactly once'
backup=$(find "$STORE/backups" -type f -name '*::_::b.txt::_::1::_::b')
cmp "$BASE/b.before" "$backup" >/dev/null || fail 'b.txt baseline is not its pre-edit content'
HOME="$BASE/home" BEDIT_HOME="$STORE" "$ROOT/target/debug/bedit-rust" -gbd "$WORK/b.txt" 1 \
  | tail -n 1 | grep -Fx 'b after' >/dev/null || fail 'b.txt rendered state is wrong'
echo '[real-vim-dynamic] small-file :e boundary complete'

run_case() {
  name=$1; script_body=$2
  BASE="$TMP/$name"; WORK="$BASE/work"; STORE="$BASE/store"
  mkdir -p "$WORK" "$STORE" "$BASE/home/.vim/plugin"
  printf 'a before\n' >"$WORK/a.txt"; printf 'b before\n' >"$WORK/b.txt"; printf 'c before\n' >"$WORK/c.txt"
  printf '%s\n' 'set nomore' "$script_body" >"$BASE/session.vim"
  (cd "$WORK" && HOME="$BASE/home" BEDIT_HOME="$STORE" BEDIT_EDITOR="$VIM" \
    BEDIT_POLL_SECS=0.01 BEDIT_DISCOVERY_SECS=0.005 \
    "$ROOT/target/debug/bvi-rust" -N -u NONE -i NONE -n -es a.txt -S "$BASE/session.vim") \
    >"$BASE/out" 2>"$BASE/err"
}

run_case read-control 'read b.txt
sleep 100m
write
quitall'
[ "$(count "$STORE" b.txt)" -eq 0 ] || fail ':r created independent b.txt history'

run_case no-save 'edit b.txt
sleep 150m
quitall'
[ "$(count "$STORE" b.txt)" -eq 0 ] || fail 'unchanged :e b.txt created history'

run_case multiple-saves 'edit b.txt
sleep 150m
call setline(1, "b save one")
write
sleep 150m
call setline(1, "b save two")
write
sleep 150m
quitall'
[ "$(count "$STORE" b.txt)" -eq 2 ] || fail 'multiple b.txt saves were not captured exactly'

run_case multiple-files 'edit b.txt
sleep 150m
call setline(1, "b changed")
write
sleep 100m
edit c.txt
sleep 150m
call setline(1, "c changed")
write
sleep 100m
quitall'
[ "$(count "$STORE" b.txt)" -eq 1 ] || fail 'b.txt missing in multi-file session'
[ "$(count "$STORE" c.txt)" -eq 1 ] || fail 'c.txt missing in multi-file session'

run_case revisit 'edit b.txt
sleep 150m
call setline(1, "b changed")
write
sleep 100m
edit a.txt
sleep 100m
call setline(1, "a changed")
write
sleep 100m
quitall'
[ "$(count "$STORE" b.txt)" -eq 1 ] || fail 'revisited session corrupted b.txt track'
[ "$(count "$STORE" a.txt)" -eq 1 ] || fail 'revisited a.txt was not captured'

run_case new-file 'edit new.txt
sleep 150m
call setline(1, "new file content")
write
quitall'
[ "$(count "$STORE" new.txt)" -eq 1 ] || fail 'new dynamic file was not final-flushed'
HOME="$BASE/home" BEDIT_HOME="$STORE" "$ROOT/target/debug/bedit-rust" -gbd "$WORK/new.txt" 1 \
  | tail -n 1 | grep -Fx 'new file content' >/dev/null || fail 'new dynamic file rendered incorrectly'

BASE="$TMP/symlink"; WORK="$BASE/work"; STORE="$BASE/store"
mkdir -p "$WORK" "$STORE" "$BASE/home"; printf 'a before\n' >"$WORK/a.txt"; printf 'target before\n' >"$WORK/target.txt"
ln -s target.txt "$WORK/link.txt"
cat >"$BASE/session.vim" <<'EOF'
set nomore
edit link.txt
sleep 150m
call setline(1, 'target after')
write
sleep 100m
quitall
EOF
(cd "$WORK" && HOME="$BASE/home" BEDIT_HOME="$STORE" BEDIT_EDITOR="$VIM" BEDIT_POLL_SECS=0.01 \
  "$ROOT/target/debug/bvi-rust" -N -u NONE -i NONE -n -es a.txt -S "$BASE/session.vim") >/dev/null 2>"$BASE/err"
[ "$(count "$STORE" target.txt)" -eq 1 ] || fail 'symlink did not retain canonical target semantics'

BASE="$TMP/excluded"; WORK="$BASE/work"; STORE="$BASE/store"
mkdir -p "$WORK" "$STORE" "$BASE/home/.vim/plugin"; printf 'a before\n' >"$WORK/a.txt"; printf 'plugin before\n' >"$BASE/home/.vim/plugin/test.vim"
cat >"$BASE/session.vim" <<EOF
set nomore
edit $BASE/home/.vim/plugin/test.vim
sleep 150m
call setline(1, 'plugin after')
write
sleep 100m
quitall
EOF
(cd "$WORK" && HOME="$BASE/home" BEDIT_HOME="$STORE" BEDIT_EDITOR="$VIM" BEDIT_POLL_SECS=0.01 \
  "$ROOT/target/debug/bvi-rust" -N -u NONE -i NONE -n -es a.txt -S "$BASE/session.vim") >/dev/null 2>"$BASE/err"
[ "$(find "$STORE/access" -type f | wc -l)" -eq 0 ] || fail 'Vim config/plugin file entered history'

echo '[real-vim-dynamic] controls, multi-save, multi-file, new, symlink, and filtering complete'

BASE="$TMP/transparent"; WORK="$BASE/work"; STORE="$BASE/store"; PREFIX="$BASE/prefix"
mkdir -p "$WORK" "$STORE" "$BASE/home"; printf 'a before\n' >"$WORK/a.txt"; printf 'b before\n' >"$WORK/b.txt"
HOME="$BASE/home" PATH=/usr/bin:/bin "$ROOT/install_bedit.sh" --non-interactive --scope user \
  --prefix "$PREFIX" --mode transparent --from-build "$ROOT/target/debug" >/dev/null
cat >"$BASE/session.vim" <<'EOF'
set nomore
edit b.txt
sleep 250m
call setline(1, 'transparent b after')
write
sleep 100m
quitall
EOF
(cd "$WORK" && HOME="$BASE/home" BEDIT_HOME="$STORE" PATH="$PREFIX/bin:/usr/bin:/bin" \
  "$PREFIX/bin/vi" -N -u NONE -i NONE -n -es a.txt -S "$BASE/session.vim") >/dev/null 2>"$BASE/err"
[ "$(count "$STORE" b.txt)" -eq 1 ] || fail 'fresh transparent vi missed b.txt'
record=$(find "$STORE/access" -type f -name '*::_::b.txt::_::1::_::a')
[ "$(awk -F '\t' '{print $4}' "$record")" = vi ] || fail 'fresh transparent vi stored wrong editor'
echo '[real-vim-dynamic] fresh transparent vi boundary complete'

BASE="$TMP/human-journey"; WORK="$BASE/work"; STORE="$BASE/store"
mkdir -p "$WORK" "$STORE" "$BASE/home"
for file in a b c; do printf '%s before\n' "$file" >"$WORK/$file.txt"; cp "$WORK/$file.txt" "$BASE/$file.before"; done
cat >"$BASE/session.vim" <<'EOF'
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
(cd "$WORK" && HOME="$BASE/home" BEDIT_HOME="$STORE" BEDIT_EDITOR="$VIM" BEDIT_POLL_SECS=0.01 \
 timeout --foreground --signal=TERM --kill-after=2 20 "$ROOT/target/debug/bvi-rust" \
 -N -u NONE -i NONE -n -es a.txt -S "$BASE/session.vim") >"$BASE/out" 2>"$BASE/err"
[ "$(count "$STORE" a.txt)" -eq 2 ] || fail 'human journey a.txt count'
[ "$(count "$STORE" b.txt)" -eq 1 ] || fail 'human journey b.txt count'
[ "$(count "$STORE" c.txt)" -eq 1 ] || fail 'human journey c.txt count'
cmp "$BASE/a.before" "$(find "$STORE/backups" -name '*::_::a.txt::_::1::_::b')" >/dev/null || fail 'human journey a backup'
pgrep -f "$BASE.*vim" >/dev/null 2>&1 && fail 'human journey stale process'
echo '[real-editor:vim][PASS] save, split, vsplit, dynamic files, revisit, controls, new file'
