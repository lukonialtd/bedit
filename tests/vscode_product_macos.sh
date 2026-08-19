#!/bin/sh
set -eu
[ "$(uname -s)" = Darwin ] || { echo '[vscode-product-macos][SKIP] native macOS required'; exit 77; }
[ "$#" -eq 1 ] || { echo 'usage: vscode_product_macos.sh arm64|x86_64' >&2; exit 2; }
case $1 in arm64|x86_64) ;; *) echo 'expected arm64 or x86_64' >&2; exit 2;; esac
[ "$(uname -m)" = "$1" ] || { echo "native architecture mismatch: $(uname -m)" >&2; exit 1; }
: "${BEDIT_VSCODE_EXECUTABLE:?absolute native VS Code executable is required}"
case $BEDIT_VSCODE_EXECUTABLE in /*) ;; *) echo 'VS Code executable must be absolute' >&2; exit 2;; esac
[ -x "$BEDIT_VSCODE_EXECUTABLE" ] || { echo 'VS Code executable is unavailable' >&2; exit 1; }
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
"$ROOT/tests/vscode_product_acceptance.sh"
echo "[vscode-product-macos] native normal-user $1 acceptance complete"
