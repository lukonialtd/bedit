#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-installed-editors.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "[installed-product][FAIL] $*" >&2; tail -n 15 "$TMP/log" 2>/dev/null || true; exit 1; }
PREFIX="$TMP/root/usr/local"; mkdir -p "$TMP/home" "$TMP/work"
DESTDIR="$TMP/root" HOME="$TMP/home" PATH=/usr/bin:/bin "$ROOT/install_bedit.sh" --non-interactive \
 --scope system --mode transparent --from-build "$ROOT/target/release" >"$TMP/log"
BIN="$PREFIX/bin"

run_ex() {
 alias=$1; wrapper=$2; commands=$3
 command -v "$alias" >/dev/null 2>&1 || return 0
 store="$TMP/$alias-store"; printf 'a before\n' >"$TMP/work/$alias-a.txt"; printf 'b before\n' >"$TMP/work/$alias-b.txt"
 printf '%s\n' "$commands" >"$TMP/$alias.vim"
 (cd "$TMP/work" && HOME="$TMP/home" BEDIT_HOME="$store" PATH="$BIN:/usr/bin:/bin" \
  timeout --foreground --signal=TERM --kill-after=2 20 "$BIN/$alias" --headless -u NONE -i NONE -n \
  "$alias-a.txt" -S "$TMP/$alias.vim") >>"$TMP/log" 2>&1 || fail "$alias journey"
 [ "$(find "$store/access" -type f -name "*::_::$alias-b.txt::_::*::_::a" | wc -l)" -eq 1 ] || fail "$alias dynamic file"
 [ "$(awk -F '\t' '{print $4}' "$(find "$store/access" -type f -name "*::_::$alias-b.txt::_::1::_::a")")" = "$alias" ] || fail "$alias identity"
 [ -x "$BIN/$wrapper" ] || fail "$wrapper named command missing"
}

run_ex nvim bnvim 'edit nvim-b.txt
sleep 150m
call setline(1, "installed nvim")
write
sleep 100m
quitall'

if [ -x /usr/bin/vim ]; then
 store="$TMP/vi-store"; printf 'a before\n' >"$TMP/work/vi-a.txt"; printf 'b before\n' >"$TMP/work/vi-b.txt"
 cat >"$TMP/vi.vim" <<'EOF'
edit vi-b.txt
sleep 150m
call setline(1, 'installed vi')
write
sleep 100m
quitall
EOF
 (cd "$TMP/work" && HOME="$TMP/home" BEDIT_HOME="$store" PATH="$BIN:/usr/bin:/bin" timeout 20 "$BIN/vi" -N -u NONE -i NONE -n -es vi-a.txt -S "$TMP/vi.vim") >>"$TMP/log" 2>&1 || fail 'vi journey'
 [ "$(find "$store/access" -type f -name '*::_::vi-b.txt::_::*::_::a' | wc -l)" -eq 1 ] || fail 'vi dynamic file'
fi

if [ -x /usr/bin/emacs ]; then
 store="$TMP/emacs-store"; printf 'a before\n' >"$TMP/work/emacs-a.txt"; printf 'b before\n' >"$TMP/work/emacs-b.txt"
 code='(progn (find-file "emacs-b.txt") (sleep-for .15) (erase-buffer) (insert "installed emacs\n") (save-buffer) (sleep-for .1) (kill-emacs 0))'
 (cd "$TMP/work" && HOME="$TMP/home" BEDIT_HOME="$store" PATH="$BIN:/usr/bin:/bin" timeout 20 "$BIN/emacs" --quick --batch emacs-a.txt --eval "$code") >>"$TMP/log" 2>&1 || fail 'emacs journey'
 [ "$(find "$store/access" -type f -name '*::_::emacs-b.txt::_::*::_::a' | wc -l)" -eq 1 ] || fail 'emacs dynamic file'
fi

if [ -x /usr/bin/nano ]; then
 HOME="$TMP/home" PATH="$BIN:/usr/bin:/bin" BEDIT_REAL_NANO=/usr/bin/nano BEDIT_NANO_WRAPPER="$BIN/nano" \
  "$ROOT/tests/real_nano_human_session.sh" >>"$TMP/log" 2>&1 || fail 'nano installed journey'
fi

DESTDIR="$TMP/root" HOME="$TMP/home" PATH=/usr/bin:/bin "$ROOT/install_bedit.sh" --non-interactive --scope system --uninstall >>"$TMP/log"
[ ! -e "$BIN/vi" ] || fail 'uninstall left vi shim'
[ "$(PATH="$BIN:/usr/bin:/bin" command -v vi)" = "$(PATH=/usr/bin:/bin command -v vi)" ] || fail 'underlying vi not exposed'
pgrep -f "$TMP" >/dev/null 2>&1 && fail 'stale installed process'
echo '[installed-product][PASS] transparent vi/nvim/nano/emacs journeys, named commands, uninstall'
