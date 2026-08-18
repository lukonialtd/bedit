#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
EMACS=${BEDIT_REAL_EMACS:-$(PATH=/usr/bin:/bin command -v emacs 2>/dev/null || true)}
[ -x "$EMACS" ] || { echo '[real-editor:emacs][SKIP] emacs unavailable'; exit 77; }
TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-real-emacs.XXXXXX")
TMP=$(CDPATH= cd -- "$TMP" && pwd -P)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "[real-editor:emacs][FAIL] $*" >&2; tail -n 15 "$TMP/err" 2>/dev/null || true; exit 1; }
count() { find "$TMP/store/access" -type f -name "*::_::$1::_::*::_::a" | wc -l; }
mkdir -p "$TMP/work" "$TMP/store" "$TMP/home/.emacs.d"
printf 'a before\n' >"$TMP/work/a.txt"; printf 'b before\n' >"$TMP/work/b.txt"; cp "$TMP/work/a.txt" "$TMP/a.before"
ELISP="(progn (find-file \"a.txt\") (sleep-for 0.15) (goto-char (point-min)) (delete-region (point-min) (point-max)) (insert \"a save one\\n\") (save-buffer) (sleep-for 0.15) (find-file \"b.txt\") (sleep-for 0.15) (goto-char (point-min)) (delete-region (point-min) (point-max)) (insert \"b saved\\n\") (save-buffer) (sleep-for 0.15) (find-file \"a.txt\") (goto-char (point-min)) (delete-region (point-min) (point-max)) (insert \"a save two\\n\") (save-buffer) (sleep-for 0.15) (kill-emacs 0))"
(cd "$TMP/work" && HOME="$TMP/home" BEDIT_HOME="$TMP/store" BEDIT_POLL_SECS=0.01 \
 timeout --foreground --signal=TERM --kill-after=2 20 "$ROOT/target/debug/bemacs-rust" --quick --batch --eval "$ELISP") >"$TMP/out" 2>"$TMP/err" || fail 'editor journey failed'
[ "$(count a.txt)" -eq 2 ] || fail "a revisions=$(count a.txt), expected 2"
[ "$(count b.txt)" -eq 1 ] || fail "b revisions=$(count b.txt), expected 1"
cmp "$TMP/a.before" "$(find "$TMP/store/backups" -name '*::_::a.txt::_::1::_::b')" >/dev/null || fail 'a backup'
HOME="$TMP/home" BEDIT_HOME="$TMP/store" "$ROOT/target/debug/bedit-rust" -gbd "$TMP/work/a.txt" 2 | grep -Fx 'a save two' >/dev/null || fail 'a render'
HOME="$TMP/home" BEDIT_HOME="$TMP/store" "$ROOT/target/debug/bedit-rust" -gbd "$TMP/work/b.txt" 1 | grep -Fx 'b saved' >/dev/null || fail 'b render'
HOME="$TMP/home" BEDIT_HOME="$TMP/store" "$ROOT/target/debug/bedit-rust" -gd "$TMP/work/b.txt" 1 | grep -F '+b saved' >/dev/null || fail 'b diff'
find "$TMP/store/access" -type f | grep -E '(\.emacs|site-lisp|autoload|\.#|#[^/]*#|~)' >/dev/null && fail 'runtime/temp pollution'
pgrep -f "$TMP.*emacs" >/dev/null 2>&1 && fail 'stale process'
echo '[real-editor:emacs][PASS] explicit save, second file, revisit, repeated save'
