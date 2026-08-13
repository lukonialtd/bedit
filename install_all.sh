#!/bin/sh
set -u
SELF_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
mkdir -p /usr/local/bin /usr/local/share/man/man1
cp -p "$SELF_DIR"/bin/* /usr/local/bin/
chmod 755 /usr/local/bin/*
find /usr/local/share/man/man1 -maxdepth 1 \( -name 'bedit.1.bak.*' -o -name 'bvi.1.bak.*' \) -exec rm -f {} \;
cp -p "$SELF_DIR"/man/man1/*.1 /usr/local/share/man/man1/
