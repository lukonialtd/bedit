#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-production-boundary.XXXXXX")
trap 'chmod -R u+w "$TMP" 2>/dev/null || true; rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "[production-boundary][FAIL] $*" >&2; exit 1; }
PREFIX="$TMP/prefix"
BUILD_DIR=${BEDIT_INSTALL_BOUNDARY_BUILD:-"$ROOT/target/release"}
HOME_DIR="$TMP/home"
STORE="$TMP/store"
mkdir -p "$HOME_DIR" "$STORE" "$TMP/work"

HOME="$HOME_DIR" PATH=/usr/bin:/bin "$ROOT/install_bedit.sh" --non-interactive \
  --scope user --prefix "$PREFIX" --mode transparent --from-build "$BUILD_DIR" >/dev/null

# Installed bare bedit starts and exits cleanly in a bounded PTY.
printf q | timeout 8 script -qec \
  "stty rows 24 cols 80; cd '$TMP/work'; HOME='$HOME_DIR' BEDIT_HOME='$STORE' TERM=xterm-256color '$PREFIX/bin/bedit'" \
  "$TMP/tui.typescript" >/dev/null
grep -F Bedit "$TMP/tui.typescript" >/dev/null || fail 'installed TUI boundary'

# Transparent vi reaches the real vi and publishes through the shared wrapper.
printf 'before\n' >"$TMP/work/vi.txt"
(cd "$TMP/work" && HOME="$HOME_DIR" BEDIT_HOME="$STORE" PATH="$PREFIX/bin:/usr/bin:/bin" \
  timeout 12 vi -es -c 'normal! ggccinstalled vi' -c wq vi.txt) >/dev/null 2>"$TMP/vi.err"
grep -Fx 'installed vi' "$TMP/work/vi.txt" >/dev/null || fail 'installed transparent vi'
HOME="$HOME_DIR" BEDIT_HOME="$STORE" "$PREFIX/bin/bedit" -gbd "$TMP/work/vi.txt" 1 | grep -Fx 'installed vi' >/dev/null || fail 'installed vi revision'

# Named bnvim protects real Neovim through the installed support payload.
if command -v nvim >/dev/null 2>&1; then
  printf 'before\n' >"$TMP/work/nvim.txt"
  (cd "$TMP/work" && HOME="$HOME_DIR" BEDIT_HOME="$STORE" BEDIT_EDITOR="$(command -v nvim)" \
    timeout 12 "$PREFIX/bin/bnvim" --headless -u NONE -i NONE -n \
    -c 'normal! ggccinstalled nvim' -c wq nvim.txt) >/dev/null 2>"$TMP/nvim.err"
  grep -Fx 'installed nvim' "$TMP/work/nvim.txt" >/dev/null || fail 'installed bnvim'
  HOME="$HOME_DIR" BEDIT_HOME="$STORE" "$PREFIX/bin/bedit" -gbd "$TMP/work/nvim.txt" 1 | grep -Fx 'installed nvim' >/dev/null || fail 'installed nvim revision'
fi

real_vi=$(PATH=/usr/bin:/bin command -v vi)
HOME="$HOME_DIR" PATH=/usr/bin:/bin "$ROOT/install_bedit.sh" --non-interactive \
  --scope user --prefix "$PREFIX" --uninstall >/dev/null
[ "$(PATH="$PREFIX/bin:/usr/bin:/bin" command -v vi)" = "$real_vi" ] || fail 'uninstall did not restore PATH vi'
[ -d "$STORE" ] || fail 'uninstall removed history store'
if pgrep -f "$PREFIX.*\(bedit\|bvi\|bnvim\)" >/dev/null 2>&1; then fail 'stale installed process'; fi

echo '[production-boundary] temp-prefix install/uninstall complete'
