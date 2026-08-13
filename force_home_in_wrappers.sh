#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)

for f in bin/bedit bin/bed bin/bvi bin/bnano bin/bemacs bin/bpico; do
  [ -f "$f" ] || continue

  cp -p "$f" "$f.homefix.$TS"

  awk '
  NR==1 { print; print "BEGIN { if ($ENV{BEDIT_HOME}) { $ENV{HOME} = $ENV{BEDIT_HOME}; } }"; next }
  { print }
  ' "$f" > "$f.tmp"

  mv "$f.tmp" "$f"
  chmod +x "$f"

  echo "[patched] $f"
done

echo "[done]"
