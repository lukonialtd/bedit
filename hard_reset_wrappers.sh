#!/usr/bin/env bash

set -u

echo "[reset] restoring original wrappers from suite tar layout"

# remove broken wrapper variants
rm -f bin/bed.perl bin/bvi.perl bin/bnano.perl bin/bemacs.perl bin/bpico.perl 2>/dev/null || true

# restore from known good backup inside suite (the earliest ones)
for f in bed bvi bnano bemacs bpico; do
  GOOD=$(ls -1t bin/$f.bak.* 2>/dev/null | tail -n1)
  if [ -n "$GOOD" ] && [ -f "$GOOD" ]; then
    cp -p "$GOOD" "bin/$f"
    chmod +x "bin/$f"
    echo "[restored] bin/$f from $GOOD"
  else
    echo "[warn] no backup found for $f"
  fi
done

echo
echo "[verify]"
head -5 bin/bed
file bin/bed
