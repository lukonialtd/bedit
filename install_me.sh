#!/bin/sh
set -u
SELF_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

mkdir -p "$HOME/bin"
cp -p "$SELF_DIR"/bin/* "$HOME/bin/"
chmod 755 "$HOME/bin/"*
if [ ! -f "$HOME/.bedit" ]; then
  cp -p "$SELF_DIR/.bedit.example" "$HOME/.bedit"
fi

"$SELF_DIR/smoke_test.sh" || exit 1
echo "Installed into $HOME/bin"
