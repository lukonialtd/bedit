#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-editor-identity.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "[editor-identity][FAIL] $*" >&2; exit 1; }
mkdir -p "$TMP/home" "$TMP/prefix" "$TMP/real" "$TMP/work"
for alias in vi nano emacs; do
  cat >"$TMP/real/$alias" <<'EOF'
#!/bin/sh
printf 'after\n' >"$1"
EOF
  chmod 755 "$TMP/real/$alias"
done
HOME="$TMP/home" PATH=/usr/bin:/bin "$ROOT/install_bedit.sh" --non-interactive --scope user \
  --prefix "$TMP/prefix" --mode transparent --from-build "$ROOT/target/debug" >/dev/null

for alias in vi nano emacs; do
  store="$TMP/$alias-store"; file="$TMP/work/$alias.txt"; printf 'before\n' >"$file"
  HOME="$TMP/home" BEDIT_HOME="$store" PATH="$TMP/prefix/bin:$TMP/real:/usr/bin:/bin" \
    "$TMP/prefix/bin/$alias" "$file" >/dev/null
  record=$(find "$store/access" -type f -name '*::_::1::_::a')
  [ "$(awk -F '\t' '{print $4}' "$record")" = "$alias" ] || fail "$alias stored wrong editor identity"
  HOME="$TMP/home" BEDIT_HOME="$store" "$TMP/prefix/bin/bedit" -ls "$file" \
    | grep -F "$alias" >/dev/null || fail "$alias list presentation missing identity"
done

store="$TMP/named-store"; file="$TMP/work/named.txt"; printf 'before\n' >"$file"
HOME="$TMP/home" BEDIT_HOME="$store" BEDIT_EDITOR="$TMP/real/vi" "$ROOT/target/debug/bvi-rust" "$file" >/dev/null
record=$(find "$store/access" -type f -name '*::_::1::_::a')
[ "$(awk -F '\t' '{print $4}' "$record")" = vi ] || fail 'named bvi stored wrong editor identity'
echo '[editor-identity] transparent and named identities complete'
