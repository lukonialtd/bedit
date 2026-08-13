#!/usr/bin/env bash

set -u

GOOD=$(ls -1t bin/bedit.bak.* bin/bedit.cleanfix.* bin/bedit.histfix.* 2>/dev/null | head -n1)

if [ -z "$GOOD" ]; then
  echo "No good backup found"
  exit 1
fi

cp -p "$GOOD" bin/bedit
chmod +x bin/bedit

echo "[restored] $GOOD -> bin/bedit"

echo
echo "[verify perl syntax]"
perl -c bin/bedit || exit 1

echo
echo "[run smoke]"
./smoke_test.sh
