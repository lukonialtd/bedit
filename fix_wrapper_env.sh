#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)

for f in bin/bed bin/bedit bin/bvi bin/bnano bin/bemacs bin/bpico; do
  [ -f "$f" ] || continue

  cp -p "$f" "$f.envfix.$TS"

  # Insert export BEFORE perl execution
  sed -i '1a export BEDIT_HOME="${BEDIT_HOME:-$HOME/bedit}"' "$f"

  echo "[patched env] $f"
done

echo "[done]"
