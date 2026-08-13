#!/usr/bin/env bash

LATEST=$(ls -1t /usr/local/bin/bedit*.bak.* 2>/dev/null | head -n 1)

if [ -n "$LATEST" ] && [ -f "$LATEST" ]; then
  cp -p "$LATEST" /usr/local/bin/bedit
  chmod 755 /usr/local/bin/bedit
  echo "[restored] /usr/local/bin/bedit from $LATEST"
else
  echo "[warn] no /usr/local/bin/bedit backup found"
fi

export PATH="$(pwd)/bin:$PATH"

echo
echo "[verify] which bedit"
which bedit
echo
echo "[verify] type -a bedit"
type -a bedit
echo
echo "[verify] head -20 bin/bedit"
sed -n '1,20p' bin/bedit
