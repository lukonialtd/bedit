#!/usr/bin/env bash

LATEST=$(ls -1t bin/bedit.bak.* bin/bedit.cleanfix.bak.* 2>/dev/null | head -n 1)

if [ -z "$LATEST" ]; then
  echo "No backup found"
  exit 1
fi

cp -p "$LATEST" bin/bedit
chmod +x bin/bedit

echo "[restored] $LATEST -> bin/bedit"

echo
echo "[verify]"
head -40 bin/bedit
