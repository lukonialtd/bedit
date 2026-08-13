#!/bin/sh
set -eu
SELF_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
"$SELF_DIR/install_bedit.sh" --prefix /usr/local --implementation rust
mkdir -p /usr/local/share/man/man1
find /usr/local/share/man/man1 -maxdepth 1 \( -name 'bedit.1.bak.*' -o -name 'bvi.1.bak.*' \) -exec rm -f {} \;
cp -p "$SELF_DIR"/man/man1/*.1 /usr/local/share/man/man1/
