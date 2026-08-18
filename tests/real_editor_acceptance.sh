#!/bin/sh
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
if [ "$(uname -s)" = Darwin ]; then
  "$ROOT/tests/stage8d_macos_discovery.sh" || exit $?
  BEDIT_HUMAN_JOURNEY_REPEATS=${BEDIT_HUMAN_JOURNEY_REPEATS:-3} \
    "$ROOT/tests/real_vim_human_journey.sh" || exit $?
  "$ROOT/tests/real_nvim_human_session.sh" || exit $?
  echo '[real-editor-acceptance][PASS] native macOS Vim/Neovim/Nano/Emacs mutation boundary'
  exit 0
fi
required=${BEDIT_REAL_EDITOR_REQUIRED:-vi,nvim,nano,emacs,ed,busybox}
GATE_TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-real-editor-gate.XXXXXX")
trap 'rm -rf "$GATE_TMP"' EXIT HUP INT TERM
mkdir -p "$GATE_TMP/ed"
failed=0; skipped=0
editor_version() {
  case $1 in
    vi) /usr/bin/vim --version 2>/dev/null | head -n 1 ;;
    nvim) /usr/bin/nvim --version 2>/dev/null | head -n 1 ;;
    nano) /usr/bin/nano --version 2>/dev/null | head -n 1 ;;
    emacs) /usr/bin/emacs --version 2>/dev/null | head -n 1 ;;
    ed) /usr/bin/ed --version 2>/dev/null | head -n 1 ;;
    busybox) /usr/bin/busybox 2>/dev/null | head -n 1 ;;
  esac
}
run_gate() {
  name=$1; shift
  echo "[real-editor:$name] START"
  editor_version "$name" || true
 "$@"; code=$?
 case $code in
  0) ;;
  77) case ",$required," in *",$name,"*) echo "[real-editor:$name][FAIL] required binary unavailable" >&2; failed=1;; *) skipped=$((skipped+1));; esac ;;
  *) failed=1 ;;
 esac
}
busybox_gate() {
  [ -x /usr/bin/busybox ] && /usr/bin/busybox --list | grep -Fx vi >/dev/null || return 77
  "$ROOT/tests/stage8e_rust_only_editor_coverage.sh"
}
run_gate vi "$ROOT/tests/real_vim_dynamic_session.sh"
run_gate nvim "$ROOT/tests/real_nvim_human_session.sh"
run_gate nano "$ROOT/tests/real_nano_human_session.sh"
run_gate emacs "$ROOT/tests/real_emacs_human_session.sh"
# shellcheck disable=SC2016 # positional parameters expand inside the child shell
run_gate ed sh -c '[ -x /usr/bin/ed ] || exit 77; printf "before\n" >"$1/a.txt"; printf "1c\nafter ed\n.\nw\nq\n" | HOME="$1" BEDIT_HOME="$1/store" BEDIT_EDITOR=/usr/bin/ed "$2/target/debug/bed-rust" "$1/a.txt" >/dev/null; test "$(find "$1/store/access" -type f | wc -l)" -eq 1' sh "$GATE_TMP/ed" "$ROOT"
run_gate busybox busybox_gate
run_gate installed "$ROOT/tests/installed_product_editor_acceptance.sh"
[ "$failed" -eq 0 ] || exit 1
echo "[real-editor-acceptance][PASS] skipped=$skipped"
