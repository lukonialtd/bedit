#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)

cp -p bin/bedit "bin/bedit.cleanfix.bak.$TS"
echo "[backup] bin/bedit -> bin/bedit.cleanfix.bak.$TS"

# Remove any exec fallback lines referencing bedit.bak or TS
grep -v 'bedit\.bak' bin/bedit | \
grep -v 'ENV.*TS' | \
grep -v 'exec .*bedit' > bin/bedit.new

mv bin/bedit.new bin/bedit
chmod +x bin/bedit

echo
echo "[verify] checking for leftover bad code"
grep -n 'bedit.bak' bin/bedit || echo "OK: no fallback"
grep -n 'ENV.*TS' bin/bedit || echo "OK: no TS usage"
echo

echo "[verify] run history"
bedit -h || true
echo
bedit -h a.txt || true
