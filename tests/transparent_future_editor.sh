#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-future-editor.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "[future-editor][FAIL] $*" >&2; exit 1; }

mkdir -p "$TMP/home" "$TMP/downstream" "$TMP/work"
HOME="$TMP/home" PATH=/usr/bin:/bin "$ROOT/install_bedit.sh" --non-interactive \
  --scope user --mode transparent --from-build "$ROOT/target/debug" >/dev/null
SHIM="$TMP/home/.local/bin/emacs"
[ -x "$SHIM" ] || fail 'emacs shim was not installed while emacs was absent from test PATH'
if HOME="$TMP/home" BEDIT_HOME="$TMP/store" PATH="$TMP/home/.local/bin:$TMP/downstream" \
  "$SHIM" "$TMP/work/a.txt" >"$TMP/missing.out" 2>"$TMP/missing.err"; then
  fail 'missing editor unexpectedly succeeded'
fi
grep -Fx 'bedit: emacs is not installed' "$TMP/missing.err" >/dev/null || fail 'unclear missing-editor error'
cat >"$TMP/downstream/emacs" <<'EOF'
#!/bin/sh
printf 'protected later\n' >"$1"
EOF
chmod 755 "$TMP/downstream/emacs"
HOME="$TMP/home" BEDIT_HOME="$TMP/store" PATH="$TMP/home/.local/bin:$TMP/downstream:/usr/bin:/bin" \
  "$SHIM" "$TMP/work/a.txt" >/dev/null
grep -Fx 'protected later' "$TMP/work/a.txt" >/dev/null || fail 'later editor was not invoked'
find "$TMP/store/access" -type f | grep . >/dev/null || fail 'later editor save was not captured'

# A second family-independent alias proves the behavior is registry machinery,
# not an Emacs-specific installer path.
MICRO="$TMP/home/.local/bin/micro"
if HOME="$TMP/home" BEDIT_HOME="$TMP/micro-store" PATH="$TMP/home/.local/bin:$TMP/downstream" \
  "$MICRO" "$TMP/work/micro.txt" 2>"$TMP/micro-missing.err"; then
  fail 'missing micro unexpectedly succeeded'
fi
grep -Fx 'bedit: micro is not installed' "$TMP/micro-missing.err" >/dev/null || fail 'micro missing-editor error'
cat >"$TMP/downstream/micro" <<'EOF'
#!/bin/sh
[ "$#" -eq 2 ] || exit 12
[ "$1" = '--label=argument with spaces' ] || exit 13
printf 'protected by generic strategy\n' >"$2"
EOF
chmod 755 "$TMP/downstream/micro"
HOME="$TMP/home" BEDIT_HOME="$TMP/micro-store" PATH="$TMP/home/.local/bin:$TMP/downstream:/usr/bin:/bin" \
  "$MICRO" '--label=argument with spaces' "$TMP/work/micro.txt" >/dev/null
grep -Fx 'protected by generic strategy' "$TMP/work/micro.txt" >/dev/null || fail 'later micro was not invoked'
find "$TMP/micro-store/access" -type f | grep . >/dev/null || fail 'later micro save was not captured'
echo '[future-editor] invocation-time resolution complete'
