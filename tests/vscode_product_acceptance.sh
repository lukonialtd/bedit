#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d /tmp/bedit-vscode-product.XXXXXX)
trap 'chmod -R u+w "$TMP" 2>/dev/null || true; rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "[vscode-product][FAIL] $*" >&2; exit 1; }

cargo build --locked --release --bins >/dev/null
mkdir -p "$TMP/home" "$TMP/product/workspace"
HOME="$TMP/home" PATH=/usr/bin:/bin "$ROOT/install_bedit.sh" --non-interactive --scope user --path-update no --from-build "$ROOT/target/release" >/dev/null
[ -x "$TMP/home/.local/bin/bedit-ide" ] || fail 'installed bedit-ide missing'
"$ROOT/tests/vscode_package.sh"
(cd "$ROOT/integrations/vscode" && npm run compile >/dev/null)
VSCODE_EXECUTABLE=${BEDIT_VSCODE_EXECUTABLE:-"$ROOT/integrations/vscode/.vscode-test/vscode-linux-x64-1.134.0/code"}
if [ "$(uname -s)" = Linux ]; then
  xvfb-run -a env HOME="$TMP/home" PATH=/usr/bin:/bin BEDIT_PRODUCT_ROOT="$TMP/product" \
    BEDIT_VSCODE_EXECUTABLE="$VSCODE_EXECUTABLE" node "$ROOT/integrations/vscode/out/test/product/runTest.js"
else
  env HOME="$TMP/home" PATH=/usr/bin:/bin BEDIT_PRODUCT_ROOT="$TMP/product" \
    BEDIT_VSCODE_EXECUTABLE="$VSCODE_EXECUTABLE" node "$ROOT/integrations/vscode/out/test/product/runTest.js"
fi
[ -d "$TMP/home/bedit" ] || fail 'VS Code and CLI did not use default local repository'

# Upgrade from an installation whose active payload predates bedit-ide.
rm "$TMP/home/.local/libexec/bedit/current/bedit-ide"
HOME="$TMP/home" PATH=/usr/bin:/bin "$ROOT/install_bedit.sh" --non-interactive --scope user --path-update no --from-build "$ROOT/target/release" >/dev/null
[ -x "$TMP/home/.local/bin/bedit-ide" ] || fail 'upgrade did not restore bedit-ide'

HOME="$TMP/home" PATH=/usr/bin:/bin "$ROOT/install_bedit.sh" --non-interactive --scope user --uninstall >/dev/null
[ ! -e "$TMP/home/.local/bin/bedit-ide" ] || fail 'uninstall left bedit-ide'
[ -d "$TMP/home/bedit" ] || fail 'uninstall removed shared history'
HOME="$TMP/home" PATH=/usr/bin:/bin "$ROOT/install_bedit.sh" --non-interactive --scope user --path-update no --from-build "$ROOT/target/release" >/dev/null
[ -x "$TMP/home/.local/bin/bedit-ide" ] || fail 'reinstall did not restore bedit-ide'
echo '[vscode-product] clean install, packaged VSIX, shared history, restart, upgrade, uninstall and reinstall complete'
