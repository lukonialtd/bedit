#!/bin/sh
set -eu
SELF_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
"$SELF_DIR/install_bedit.sh" --prefix "$HOME" --implementation rust
if [ ! -f "$HOME/.bedit" ]; then
  cp -p "$SELF_DIR/.bedit.example" "$HOME/.bedit"
fi

"$SELF_DIR/smoke_test.sh" || exit 1
echo "Installed into $HOME/bin"
