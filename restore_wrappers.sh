#!/usr/bin/env bash

for f in bin/bed bin/bvi bin/bnano bin/bemacs bin/bpico; do
  LATEST=$(ls -1t "$f".homefix.* "$f".envfix.* "$f".envfix2.* 2>/dev/null | head -n1)
  [ -f "$LATEST" ] && cp -p "$LATEST" "$f"
  rm -f "$f.perl"
  chmod +x "$f"
  echo "[restored] $f"
done
