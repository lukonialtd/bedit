#!/usr/bin/env bash

LATEST_BEDIT_BAK=$(ls -1t bin/bedit.bak.* 2>/dev/null | head -n 1)
LATEST_MAN_BAK=$(ls -1t man/man1/bedit.1.bak.* 2>/dev/null | head -n 1)

if [ -z "$LATEST_BEDIT_BAK" ]; then
  echo "[error] no bin/bedit backup found"
  exit 1
fi

cp -p "$LATEST_BEDIT_BAK" bin/bedit
chmod 755 bin/bedit
echo "[restore] bin/bedit <- $LATEST_BEDIT_BAK"

if [ -n "$LATEST_MAN_BAK" ]; then
  cp -p "$LATEST_MAN_BAK" man/man1/bedit.1
  echo "[restore] man/man1/bedit.1 <- $LATEST_MAN_BAK"
fi

echo
echo "[verify] which bedit"
which bedit || true
echo
echo "[verify] type -a bedit"
type -a bedit || true
echo
echo "[verify] head -40 bin/bedit"
sed -n '1,40p' bin/bedit
echo
echo "[verify] bedit -h"
bedit -h || true
echo
echo "[verify] bedit -h a.txt"
bedit -h a.txt || true
