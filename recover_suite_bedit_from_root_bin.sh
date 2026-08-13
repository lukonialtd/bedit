#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)

if [ ! -f /root/bin/bedit ]; then
  echo "[error] /root/bin/bedit not found"
  exit 1
fi

if [ -f bin/bedit ]; then
  cp -p bin/bedit "bin/bedit.bak.$TS"
  echo "[backup] bin/bedit -> bin/bedit.bak.$TS"
fi

cp -p /root/bin/bedit bin/bedit
chmod 755 bin/bedit
echo "[restore] bin/bedit <- /root/bin/bedit"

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
echo

echo "[verify] bedit -s one"
bedit -s one || true
