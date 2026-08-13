#!/usr/bin/env bash
set -u

VERSION="${1:-}"

if [ -z "$VERSION" ]; then
  echo "usage: ./build_rc.sh v11.1.1"
  exit 1
fi

OUTFILE="bedit-${VERSION}.tar.gz"

rm -f "$OUTFILE"

tar \
  --exclude="./${OUTFILE}" \
  --exclude='./*.tar.gz' \
  -czf "$OUTFILE" \
  .

echo "[built] $OUTFILE"
