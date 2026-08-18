#!/bin/sh
set -eu

[ "$#" -eq 1 ] || { echo 'usage: verify_macos_release_archive.sh ARCHIVE' >&2; exit 2; }
ARCHIVE=$1
TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-macos-release-verify.XXXXXX")
TMP=$(CDPATH= cd -- "$TMP" && pwd -P)
trap 'chmod -R u+w "$TMP" 2>/dev/null || true; rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "bedit macOS release verification: $*" >&2; exit 1; }
[ "$(uname -s)" = Darwin ] || fail 'native macOS host required'
case $(basename "$ARCHIVE") in
  bedit-macos-x86_64.tar.gz) expected_arch=x86_64 ;;
  bedit-macos-arm64.tar.gz) expected_arch=arm64 ;;
  *) fail 'unexpected macOS archive name' ;;
esac
top=$(basename "$ARCHIVE" .tar.gz)
mkdir "$TMP/extract" "$TMP/home" "$TMP/store"
tar -xzf "$ARCHIVE" -C "$TMP/extract"
RELEASE="$TMP/extract/$top"
[ -x "$RELEASE/install_bedit.sh" ] || fail 'installer missing'
for name in bedit bed bvi bnvim bnano bpico bemacs; do
  binary="$RELEASE/payload/$name-rust"
  [ -x "$binary" ] || fail "payload missing $name-rust"
  file "$binary" | grep -F 'Mach-O 64-bit' >/dev/null || fail "$name-rust is not Mach-O"
  file "$binary" | grep -F "$expected_arch" >/dev/null || fail "$name-rust architecture mismatch"
  if strings "$binary" | grep -F 'BEDIT_TEST_REPOSITORY_OPEN_MARKER' >/dev/null; then
    fail "$name-rust contains debug repository race hook"
  fi
done
[ "$("$RELEASE/payload/bedit-rust" --version)" = 'bedit 0.1.0' ] || fail 'version mismatch'
"$RELEASE/payload/bedit-rust" --editor-registry | grep -Fx 'vi bvi' >/dev/null || fail 'registry boundary'
HOME="$TMP/home" "$RELEASE/install_bedit.sh" --non-interactive --scope user \
  --path-update no --prefix "$TMP/home/prefix" >"$TMP/install.out" 2>"$TMP/install.err" ||
  { sed -n '1,120p' "$TMP/install.err" >&2; fail 'normal-user installation failed'; }
[ -x "$TMP/home/prefix/bin/bedit" ] || fail 'installed command missing'
if HOME="$TMP/home" "$RELEASE/install_bedit.sh" --non-interactive --scope system \
  --prefix "$TMP/system-prefix" >"$TMP/system.out" 2>"$TMP/system.err"; then
  fail 'privileged installation unexpectedly succeeded'
fi
grep -F 'privileged macOS installation is unsupported' "$TMP/system.err" >/dev/null ||
  fail 'privileged installation did not fail closed clearly'
[ ! -e "$TMP/system-prefix" ] || fail 'failed privileged installation left a prefix'

echo "verified native normal-user install and privileged fail-closed $(basename "$ARCHIVE")"
